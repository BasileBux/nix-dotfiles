#!/usr/bin/env python3
"""Synthetic-data tests for media_watchdog. Run: python3 test_media_watchdog.py"""

import os
import sqlite3
import sys
import tempfile
import time
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import media_watchdog as mw

FAILURES = []


def check(name, condition, detail=""):
    if condition:
        print(f"ok   {name}")
    else:
        print(f"FAIL {name} {detail}")
        FAILURES.append(name)


BASE_CFG = {
    "ntfy": {"publish": "http://127.0.0.1:2586", "public": "https://x", "topics": {"alerts": "a", "log": "l"}},
    "qbittorrent": {"url": "http://127.0.0.1:8081", "categories": ["fam-tv", "fam-movies"]},
    "downloads_dir": None,
    "thresholds": {
        "check_delay_s": 300, "stall_minutes": 30, "import_pending_minutes": 10,
        "pending_approval_hours": 2, "stalled_pipeline_hours": 12, "not_in_arr_minutes": 60,
        "disk_warn_gib": 100, "disk_urgent_gib": 20, "arr_unreachable_after": 3,
        "clear_minutes": 15, "stale_cycle_minutes": 10,
    },
    "policy": {},
    "notify": {"resolved": "digest", "renotify_hours": {"page": [6, 12, 24]}},
    "agent": {"enable": False, "model": "m", "timeout": 5, "daily_budget": 3},
}


class Clock:
    def __init__(self, start=None):
        self.t = start if start is not None else time.time()

    def __call__(self):
        return self.t

    def tick(self, seconds):
        self.t += seconds


class Patches:
    """Collect what would be pushed, with time under the test's control."""

    def __init__(self, start=None):
        self.clock = Clock(start)
        self.sent = []
        self._now = mw.now
        self._publish = mw.publish_ntfy

    def __enter__(self):
        mw.now = self.clock
        mw.publish_ntfy = lambda cfg, topic, title, body, priority, tags, click: self.sent.append(
            {"topic": topic, "title": title, "body": body, "priority": priority})
        return self

    def __exit__(self, *_):
        mw.now = self._now
        mw.publish_ntfy = self._publish


class FakeArr:
    def __init__(self, name, web):
        self.name, self._web = name, web

    def web(self, path=""):
        return self._web + path


class FakeQbt:
    def __init__(self, trackers=None):
        self._trackers = trackers or []

    def trackers(self, _hash):
        return self._trackers


class FakeSeerr:
    def __init__(self, requests=None, issues=None):
        self._requests, self._issues = requests or [], issues or []

    def get(self, path, **params):
        return {"results": self._requests if path == "request" else self._issues}

    def web(self, path=""):
        return "http://seerr" + path


def new_state():
    directory = tempfile.mkdtemp()
    return mw.open_db(os.path.join(directory, "state.db"))


def torrent(**overrides):
    base = {
        "hash": "abc123", "name": "Some.Show.S01E01.1080p", "category": "fam-tv",
        "state": "downloading", "progress": 0.0, "sizeleft": 4_000_000_000,
        "num_seeds": 0, "num_complete": 0, "dlspeed": 0, "size": 4_000_000_000,
    }
    base.update(overrides)
    return base


def snapshot(torrents=(), queue=None, items=None, history=None):
    snap = mw.Snapshot()
    snap.arrs = {"radarr": FakeArr("radarr", "http://radarr"), "sonarr": FakeArr("sonarr", "http://sonarr")}
    snap.torrents = {t["hash"].lower(): t for t in torrents}
    snap.queue = queue or {"radarr": [], "sonarr": []}
    snap.history = history or {}
    snap.history_records = {}
    snap.items = {"radarr": {i["id"]: i for i in (items or [])}, "sonarr": {}}
    snap.by_tmdb = {i["tmdbId"]: i | {"_arr": "radarr"} for i in (items or []) if i.get("tmdbId")}
    snap.health = {}
    snap.rootfolder_free = {}
    snap.indexers = []
    return snap


def test_no_peers():
    conn = new_state()
    cfg = BASE_CFG
    snap = snapshot([torrent()])
    conn.execute(
        "INSERT INTO watches(hash, title, arr, item_id, release, indexer, category, created, due)"
        " VALUES(?,?,?,?,?,?,?,?,?)",
        ("abc123", "Some Show", "sonarr", 1, "Some.Show.S01E01.1080p", "Torrent9 (Prowlarr)",
         "fam-tv", time.time() - 400, 0),
    )
    cycle = mw.Cycle(cfg, conn)
    mw.check_watches(snap, cycle, cfg, FakeQbt())
    finding = cycle.findings.get("watch:abc123")
    check("no-peers detected", finding is not None and finding.cls == "no-peers",
          finding.cls if finding else "none")
    check("no-peers is high", finding and finding.severity == "high")
    check("no-peers carries the indexer", finding and finding.facts.get("indexer") == "Torrent9 (Prowlarr)")


def test_tracker_dead():
    conn = new_state()
    snap = snapshot([torrent()])
    conn.execute(
        "INSERT INTO watches(hash, title, arr, release, category, created, due) VALUES(?,?,?,?,?,?,?)",
        ("abc123", "Some Show", "sonarr", "rel", "fam-tv", time.time() - 400, 0),
    )
    cycle = mw.Cycle(BASE_CFG, conn)
    qbt = FakeQbt(trackers=[{"status": 4, "tier": 0}, {"status": 1, "tier": 1}])
    mw.check_watches(snap, cycle, BASE_CFG, qbt)
    finding = cycle.findings.get("watch:abc123")
    check("tracker-dead detected", finding is not None and finding.cls == "tracker-dead",
          finding.cls if finding else "none")


def test_stalled_after_no_progress():
    conn = new_state()
    snap = snapshot([torrent(state="downloading", progress=0.42, num_seeds=5,
                             num_complete=9, dlspeed=0)])
    conn.execute(
        "INSERT INTO watches(hash, title, arr, release, category, created, due) VALUES(?,?,?,?,?,?,?)",
        ("abc123", "Some Show", "sonarr", "rel", "fam-tv", time.time() - 4000, 0),
    )
    conn.execute("INSERT INTO progress(hash, sizeleft, changed) VALUES(?,?,?)",
                 ("abc123", 4_000_000_000, time.time() - 3600))
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_watches(snap, cycle, BASE_CFG, FakeQbt())
    finding = cycle.findings.get("watch:abc123")
    check("stalled detected", finding is not None and finding.cls == "stalled",
          finding.cls if finding else "none")


def test_healthy_is_silent():
    conn = new_state()
    snap = snapshot([torrent(state="downloading", progress=0.5, num_seeds=12,
                             num_complete=40, dlspeed=2_000_000)])
    conn.execute(
        "INSERT INTO watches(hash, title, arr, release, category, created, due) VALUES(?,?,?,?,?,?,?)",
        ("abc123", "Some Show", "sonarr", "rel", "fam-tv", time.time() - 400, 0),
    )
    conn.execute("INSERT INTO progress(hash, sizeleft, changed) VALUES(?,?,?)",
                 ("abc123", 4_000_000_000, time.time() - 10))
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_watches(snap, cycle, BASE_CFG, FakeQbt())
    check("healthy download stays silent", not cycle.findings, list(cycle.findings))


def test_before_check_delay_silent():
    conn = new_state()
    snap = snapshot([torrent()])
    conn.execute(
        "INSERT INTO watches(hash, title, arr, release, category, created, due) VALUES(?,?,?,?,?,?,?)",
        ("abc123", "Some Show", "sonarr", "rel", "fam-tv", time.time() - 10, time.time() + 300),
    )
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_watches(snap, cycle, BASE_CFG, FakeQbt())
    check("watch not due yet is skipped", not cycle.findings)


def test_import_blocked_from_queue():
    conn = new_state()
    record = {
        "downloadId": "ABC123", "title": "Some.Show.S01E01.1080p", "seriesId": 1,
        "trackedDownloadStatus": "warning", "trackedDownloadState": "importPending",
        "statusMessages": [{"title": "Import failed", "messages": ["No files found are eligible for import in /volume1/media/genome-downloads/fam/tv/x"]}],
        "added": "2026-11-15T10:00:00Z", "status": "completed",
    }
    snap = snapshot([torrent(state="uploading", progress=1.0)], queue={"radarr": [], "sonarr": [record]})
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_queue(snap, cycle, BASE_CFG)
    finding = cycle.findings.get("import:sonarr:abc123")
    check("import-blocked detected", finding is not None and finding.cls == "import-blocked",
          finding.cls if finding else "none")
    check("import-blocked quotes the arr message",
          finding and "No files found" in finding.body)


def test_import_path_is_urgent():
    conn = new_state()
    record = {
        "downloadId": "abc123", "title": "X", "movieId": 5, "trackedDownloadStatus": "error",
        "trackedDownloadState": "importPending",
        "statusMessages": [{"title": "Import failed", "messages": ["/volume1/media/genome-downloads/fam is not accessible"]}],
        "added": "2026-11-15T10:00:00Z",
    }
    snap = snapshot([torrent(state="uploading", progress=1.0)], queue={"radarr": [record], "sonarr": []})
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_queue(snap, cycle, BASE_CFG)
    finding = list(cycle.findings.values())[0]
    check("nfs/import path problem is urgent", finding.cls == "import-path" and finding.severity == "urgent",
          f"{finding.cls}/{finding.severity}")


def test_personal_torrent_ignored():
    conn = new_state()
    record = {
        "downloadId": "abc123", "title": "X", "seriesId": 1, "trackedDownloadStatus": "warning",
        "trackedDownloadState": "importPending",
        "statusMessages": [{"title": "", "messages": ["No files found are eligible for import"]}],
        "added": "2026-11-15T10:00:00Z",
    }
    snap = snapshot([torrent(category="movies")], queue={"radarr": [], "sonarr": [record]})
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_queue(snap, cycle, BASE_CFG)
    check("non-fam-* download ignored", not cycle.findings, list(cycle.findings))


def test_health_classes():
    conn = new_state()
    snap = snapshot()
    snap.indexers = [{"name": name, "enable": True}
                     for name in ("Torrent9", "The Pirate Bay", "Nyaa.si", "YTS", "nekoBT")]
    snap.prowlarr_web = "http://prowlarr/settings/indexers"
    snap.health = {
        "radarr": [
            {"source": "IndexerStatusCheck", "type": "warning",
             "message": "Indexers unavailable due to failures: Torrent9 (Prowlarr)"},
            {"source": "DownloadClientCheck", "type": "error",
             "message": "Unable to communicate with qBittorrent"},
        ],
        "sonarr": [
            {"source": "IndexerStatusCheck", "type": "warning",
             "message": "Indexers unavailable due to failures: Torrent9 (Prowlarr)"},
        ],
        "prowlarr": [
            {"source": "Indexer", "type": "warning", "message": "Indexer failures: Torrent9, YTS"},
        ],
    }
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_health(snap, cycle)
    classes = {f.cls: f for f in cycle.findings.values()}
    check("client-down is urgent",
          "client-down" in classes and classes["client-down"].severity == "urgent")
    indexers = {key: finding for key, finding in cycle.findings.items() if key.startswith("indexer:")}
    check("one incident per indexer, whatever the number of arrs",
          sorted(indexers) == ["indexer:torrent9", "indexer:yts"], sorted(indexers))
    check("indexer incident names its sources",
          indexers.get("indexer:torrent9")
          and set(indexers["indexer:torrent9"].facts["sources"]) == {"prowlarr", "radarr", "sonarr"},
          indexers.get("indexer:torrent9") and indexers["indexer:torrent9"].facts)
    check("indexer trouble is digest-route",
          indexers.get("indexer:torrent9") and mw.class_policy(BASE_CFG, indexers["indexer:torrent9"])["route"] == "digest")
    check("no all-down incident while one indexer is fine", "indexer:all" not in cycle.findings)


def test_unparseable_indexer_health_stays_visible():
    conn = new_state()
    snap = snapshot()
    snap.health = {"prowlarr": [{"source": "Indexer", "type": "warning",
                                "message": "Indexer 'Nyaa.si' is unavailable due to failures: most recent "
                                           "failure was a timeout"}]}
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_health(snap, cycle)
    findings = list(cycle.findings.values())
    check("an unparseable indexer warning is kept, not dropped", len(findings) == 1, [f.title for f in findings])
    check("and it stays off the phone",
          findings and mw.class_policy(BASE_CFG, findings[0])["route"] == "digest")


def test_all_down_route_depends_on_consequence():
    conn = new_state()
    snap = snapshot()
    snap.indexers = [{"name": name, "enable": True} for name in ("Torrent9", "YTS")]
    snap.health = {
        "radarr": [{"source": "IndexerStatusCheck", "type": "warning",
                    "message": ("Indexers unavailable due to failures: All search-capable indexers "
                                "are temporarily unavailable due to recent indexer errors")}],
    }
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_health(snap, cycle)
    finding = cycle.findings.get("indexer:all")
    check("total indexer outage detected", finding is not None and finding.cls == "indexer-all-down")
    check("outage with nothing waiting stays in the digest", finding and finding.route == "digest",
          finding and finding.route)

    blocked = mw.Cycle(BASE_CFG, conn)
    blocked.blocked = True  # someone's request has no file
    mw.check_health(snap, blocked)
    check("outage blocking a request pages",
          blocked.findings.get("indexer:all") and blocked.findings["indexer:all"].route == "page",
          blocked.findings.get("indexer:all") and blocked.findings["indexer:all"].route)


def test_escalation_pages_immediately():
    with Patches() as patch:
        conn = new_state()
        snap = snapshot()
        snap.indexers = [{"name": "Torrent9", "enable": True}]
        snap.health = {"radarr": [{"source": "IndexerStatusCheck", "type": "warning",
                                 "message": ("Indexers unavailable due to failures: All search-capable "
                                             "indexers are temporarily unavailable")}]}
        for _ in range(50):
            cycle = mw.Cycle(BASE_CFG, conn)
            mw.check_health(snap, cycle)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("a total outage nobody is waiting on stays quiet", not patch.sent, patch.sent)
        for _ in range(2):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.blocked = True
            mw.check_health(snap, cycle)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("the same outage pages as soon as it blocks a request",
              len(patch.sent) == 1, patch.sent)


def test_update_available_is_digest_only():
    conn = new_state()
    snap = snapshot()
    snap.health = {"radarr": [{"source": "UpdateCheck", "type": "warning",
                              "message": "New update is available: v7.0.3.10918"}]}
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_health(snap, cycle)
    finding = cycle.findings.get("health:radarr:update")
    check("update availability is recorded", finding is not None)
    check("update availability never pages",
          finding and mw.class_policy(BASE_CFG, finding)["route"] == "digest",
          finding and mw.class_policy(BASE_CFG, finding)["route"])
    with Patches() as patch:
        cycle = mw.Cycle(BASE_CFG, conn)
        mw.check_health(snap, cycle)
        mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        check("update availability pushes nothing", not patch.sent, patch.sent)
        mw.cmd_digest(BASE_CFG, conn, dry=False, verbose=False)
        body = patch.sent[-1]["body"] if patch.sent else ""
        check("the digest mentions the waiting update once", "wants an update" in body, body)


def test_request_not_released_is_silent():
    conn = new_state()
    movie = {"id": 5, "title": "Dune: Part Three", "tmdbId": 1170608, "hasFile": False,
             "isAvailable": False, "status": "announced"}
    request = {"id": 5, "status": 2, "createdAt": "2026-11-03T19:06:04.000Z",
               "requestedBy": {"displayName": "Marie"},
               "media": {"mediaType": "movie", "tmdbId": 1170608, "status": 3}}
    snap = snapshot(items=[movie])
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_requests(snap, cycle, BASE_CFG, FakeSeerr(requests=[request]))
    check("unreleased film is silent", not cycle.findings, list(cycle.findings))


def test_request_released_not_grabbed():
    conn = new_state()
    movie = {"id": 6, "title": "Old Film", "tmdbId": 42, "hasFile": False,
             "isAvailable": True, "status": "released"}
    old = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3 * 86400))
    request = {"id": 9, "status": 2, "createdAt": old, "requestedBy": {"displayName": "Marie"},
               "media": {"mediaType": "movie", "tmdbId": 42, "status": 3}}
    snap = snapshot(items=[movie])
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_requests(snap, cycle, BASE_CFG, FakeSeerr(requests=[request]))
    finding = cycle.findings.get("request:9")
    check("released-but-not-grabbed detected", finding is not None and finding.cls == "request-stalled",
          finding.cls if finding else "none")
    check("a waiting request marks the pipeline blocked", cycle.blocked)
    check("the digest knows what is waiting",
          "Old Film" in (mw.kv_get(conn, "waiting", "[]") or ""), mw.kv_get(conn, "waiting", "[]"))


def test_request_missing_in_arr():
    conn = new_state()
    old = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3 * 86400))
    request = {"id": 10, "status": 2, "createdAt": old, "requestedBy": {"displayName": "Marie"},
               "media": {"mediaType": "movie", "tmdbId": 999, "status": 3}}
    snap = snapshot()
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_requests(snap, cycle, BASE_CFG, FakeSeerr(requests=[request]))
    finding = cycle.findings.get("request:10")
    check("missing-in-arr detected", finding is not None and finding.cls == "request-not-in-arr",
          finding.cls if finding else "none")


def test_pending_approval():
    conn = new_state()
    old = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 5 * 3600))
    request = {"id": 11, "status": 1, "createdAt": old, "requestedBy": {"displayName": "Marie"},
               "media": {"mediaType": "movie", "tmdbId": 7, "status": 2}}
    snap = snapshot()
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_requests(snap, cycle, BASE_CFG, FakeSeerr(requests=[request]))
    check("stuck approval detected", "request:11" in cycle.findings)


def test_issue_created():
    conn = new_state()
    issue = {"id": 3, "status": 1, "issueType": "video", "problemSeason": 2, "problemEpisode": 4,
             "createdBy": {"displayName": "Marie"},
             "media": {"mediaType": "tv", "tmdbId": 1234},
             "comments": [{"message": "no subtitles"}]}
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.check_issues(cycle, BASE_CFG, FakeSeerr(issues=[issue]))
    finding = cycle.findings.get("issue:3")
    check("user issue is urgent", finding is not None and finding.severity == "urgent")
    check("issue includes the comment", finding and "no subtitles" in finding.body)


def test_reachability_threshold():
    conn = new_state()
    cfg = dict(BASE_CFG)

    def boom():
        raise mw.FetchError("connection refused")

    for expected in (1, 2, 3):
        cycle = mw.Cycle(cfg, conn)
        mw.check_reachability(cycle, cfg, {"radarr": boom})
        check(f"one failure does not page (attempt {expected})" if expected < 3
              else "third failure pages", bool(cycle.findings) == (expected == 3),
              list(cycle.findings))


def test_page_once_then_clear_silently():
    with Patches() as patch:
        conn = new_state()
        finding = mw.Finding("watch:x", "watch:", "torrent-error", "urgent", "Torrent error: X", "body")

        for _ in range(3):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.add(finding)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("first incident pushed once", len(patch.sent) == 1, patch.sent)

        # Five quiet minutes are not a resolution.
        for _ in range(5):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.own("watch:")
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("no push while the incident is still open", len(patch.sent) == 1, patch.sent)
        check("incident kept open during the clearing window",
              conn.execute("SELECT resolved_at FROM incidents").fetchone()["resolved_at"] is None)

        for _ in range(12):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.own("watch:")
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("incident closed once it stayed away",
              conn.execute("SELECT resolved_at FROM incidents").fetchone()["resolved_at"] is not None)
        check("clearing never pushes", len(patch.sent) == 1, patch.sent)

        cycle = mw.Cycle(BASE_CFG, conn)
        cycle.add(finding)
        mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        check("a new episode pages again", len(patch.sent) == 2, patch.sent)
        check("the reopening is counted for the digest",
              conn.execute("SELECT flaps FROM incidents").fetchone()["flaps"] == 1)


def test_class_change_restarts_the_window():
    with Patches() as patch:
        conn = new_state()
        first = mw.Finding("watch:x", "watch:", "no-peers", "high", "Stalled at 0%", "b")
        second = mw.Finding("watch:x", "watch:", "import-blocked", "high", "Stalled at 43%", "b")
        cycle = mw.Cycle(BASE_CFG, conn)
        cycle.add(first)
        mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        # import-blocked has a 10 min confirmation window of its own.
        cycle = mw.Cycle(BASE_CFG, conn)
        cycle.add(second)
        mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        check("a new class waits for its own confirmation window", len(patch.sent) == 1, patch.sent)
        for _ in range(11):
            patch.clock.tick(60)
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.add(second)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        check("and pages once it has survived it", len(patch.sent) == 2, patch.sent)


def test_renotify_backoff_stops():
    with Patches() as patch:
        conn = new_state()
        finding = mw.Finding("disk:/vol", "disk:", "disk-low", "medium", "Disk low", "body")
        for _ in range(60):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.add(finding)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(3600)
        # first push, then 6h, 12h and 24h later: nothing after the schedule ends.
        check("renotify backs off and stops", len(patch.sent) == 4, len(patch.sent))


def test_one_push_per_class_per_cycle():
    with Patches() as patch:
        conn = new_state()
        cycle = mw.Cycle(BASE_CFG, conn)
        for name in ("a", "b", "c"):
            cycle.add(mw.Finding(f"disk:/vol{name}", "disk:", "disk-low", "medium", "Disk low", "body"))
        mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
        check("three findings, one push", len(patch.sent) == 1, patch.sent)
        check("the push lists them", patch.sent and "3 ×" in patch.sent[0]["title"], patch.sent)


def test_agent_only_for_allowed_classes():
    calls = []

    class Completed:
        returncode = 0
        stdout = "The import is blocked.\nUsually a path mismatch.\nOpen Activity > Queue."

    original_run = mw.subprocess.run

    def fake_run(argv, **kwargs):
        calls.append(argv)
        return Completed()

    mw.subprocess.run = fake_run
    with Patches() as patch:
        cfg = dict(BASE_CFG, agent={"enable": True, "model": "m", "timeout": 5, "daily_budget": 3})
        conn = new_state()
        for finding in (
            mw.Finding("indexer:x", "indexer:", "indexer-down", "medium", "t", "b"),
            mw.Finding("watch:x", "watch:", "torrent-error", "urgent", "t", "b"),
        ):
            cycle = mw.Cycle(cfg, conn)
            cycle.add(finding)
            mw.dispatch(cfg, conn, cycle, dry=False, verbose=False)
        check("no agent call for non-allowlisted classes", not calls, calls)
        check("those incidents are still pushed", len(patch.sent) == 1, patch.sent)
        cycle = mw.Cycle(cfg, conn)
        cycle.add(mw.Finding("import:radarr:x", "import:", "import-blocked", "high", "t", "b"))
        for _ in range(11):
            patch.clock.tick(60)
            mw.dispatch(cfg, conn, cycle, dry=False, verbose=False)
        check("the agent runs for an allowlisted incident", len(calls) == 1, calls)
    mw.subprocess.run = original_run


def test_tripwire():
    with Patches() as patch:
        conn = new_state()
        clock = patch.clock
        for key in ("last_cycle", "last_dispatch", "last_ok"):
            mw.kv_set(conn, key, clock())
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("fresh cycle does not trip", not patch.sent)
        mw.kv_set(conn, "last_cycle", clock() - 3600)
        mw.kv_set(conn, "last_dispatch", clock() - 3600)
        mw.kv_set(conn, "last_ok", clock() - 3600)
        for _ in range(12):
            mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
            clock.tick(300)
        check("a dead watchdog pages once, not every 5 minutes", len(patch.sent) == 1, patch.sent)
        check("the page says it stopped cycling",
              "not completed a cycle" in patch.sent[0]["body"], patch.sent[0]["body"])
        clock.tick(5 * 3600)
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("it comes back on the renotify schedule", len(patch.sent) == 2, patch.sent)
        for _ in range(60):
            clock.tick(3600)
            mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("and then stops, like any other incident", len(patch.sent) == 4, len(patch.sent))
        for key in ("last_cycle", "last_dispatch", "last_ok"):
            mw.kv_set(conn, key, clock())
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("recovery resets the schedule", mw.kv_get(conn, "tripwire_notify_count") == "0")


def test_tripwire_separates_a_dead_nas_from_a_wedged_watchdog():
    with Patches() as patch:
        conn = new_state()
        clock = patch.clock
        # The NAS is off: the poll fails, but the cycle still reaches dispatch and
        # records the arr as unreachable, so the tripwire has nothing to say.
        mw.kv_set(conn, "last_cycle", clock())
        mw.kv_set(conn, "last_dispatch", clock())
        mw.kv_set(conn, "last_ok", clock() - 3 * 3600)
        mw.kv_set(conn, "last_error", "radarr: connection timed out")
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("an unreachable NAS never trips the tripwire", not patch.sent, patch.sent)
        # Now every cycle hangs before it can decide anything and gets killed.
        mw.kv_set(conn, "last_dispatch", clock() - 1800)
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
        check("a cycle that never decides does trip it", len(patch.sent) == 1, patch.sent)
        check("and the message names that symptom",
              "reached its checks" in patch.sent[0]["body"], patch.sent[0]["body"])


def test_snooze_pauses_the_whole_watcher():
    with Patches() as patch:
        conn = new_state()
        clock = patch.clock
        until = datetime.fromtimestamp(clock() + 12 * 3600).isoformat(timespec="minutes")
        cfg = dict(BASE_CFG, snooze_until=until)
        touched = []
        original = mw.build_clients
        mw.build_clients = lambda config: touched.append(config)
        try:
            mw.cmd_cycle(cfg, conn, dry=False, verbose=False)
        finally:
            mw.build_clients = original
        check("a snoozed cycle never touches the stack", not touched, touched)
        check("it still stamps both heartbeats",
              float(mw.kv_get(conn, "last_cycle", 0)) == clock()
              and float(mw.kv_get(conn, "last_dispatch", 0)) == clock())
        mw.kv_set(conn, "last_cycle", clock() - 3600)
        mw.kv_set(conn, "last_dispatch", clock() - 3600)
        mw.cmd_tripwire(cfg, conn, dry=False, verbose=False)
        check("the tripwire honours the pause", not patch.sent, patch.sent)
        mw.cmd_digest(cfg, conn, dry=False, verbose=False)
        check("and the digest is skipped", not patch.sent, patch.sent)
        clock.tick(13 * 3600)
        check("the pause expires on its own", not mw.snoozed(cfg))
        mw.cmd_tripwire(cfg, conn, dry=False, verbose=False)
        check("after which the tripwire is live again", len(patch.sent) == 1, patch.sent)


def test_killed_cycle_is_not_a_clean_cycle():
    with Patches() as patch:
        conn = new_state()
        clock = patch.clock
        original = mw.collect
        mw.collect = lambda *a, **k: mw.handle_term(15, None)
        try:
            mw.cmd_cycle(BASE_CFG, conn, dry=False, verbose=False)
            raised = False
        except SystemExit:
            raised = True
        finally:
            mw.collect = original
        check("SIGTERM unwinds the cycle instead of killing it outright", raised)
        check("the killed cycle still records that it ran",
              float(mw.kv_get(conn, "last_cycle", 0)) == clock())
        check("but not that it decided anything", not mw.kv_get(conn, "last_dispatch"))


def test_probes_run_in_parallel():
    def dead():
        time.sleep(0.3)
        raise mw.FetchError("no route to host")

    started = time.time()
    errors = mw.probe_all({f"arr{index}": dead for index in range(5)})
    elapsed = time.time() - started
    check("five dead endpoints cost one timeout, not five", elapsed < 0.9, f"{elapsed:.2f}s")
    check("and every failure is still reported", len(errors) == 5, errors)



def test_register_watches_ignores_personal():
    conn = new_state()
    hist = [{"id": 10, "eventType": "grabbed", "downloadId": "AAA", "sourceTitle": "r", "movieId": 1,
             "data": {"indexer": "X"}}]
    snap = snapshot([torrent(hash="aaa"), torrent(hash="bbb", category="movies", name="personal")])
    snap.history_records = {"radarr": hist}
    cycle = mw.Cycle(BASE_CFG, conn)
    mw.register_watches(snap, cycle, BASE_CFG)  # first run only sets the cursor
    check("cursor initialised without paging history", conn.execute("SELECT COUNT(*) c FROM watches").fetchone()["c"] == 1)
    conn.execute("DELETE FROM watches")
    mw.register_watches(snap, cycle, BASE_CFG)
    hashes = [r["hash"] for r in conn.execute("SELECT hash FROM watches")]
    check("only fam-* torrents are watched", hashes == ["aaa"], hashes)


def test_digest_runs():
    with Patches() as patch:
        conn = new_state()
        mw.log_event(conn, "grab", "radarr: X")
        mw.cmd_digest(BASE_CFG, conn, dry=False, verbose=False)
        check("digest published", len(patch.sent) == 1 and "grabbed" in patch.sent[0]["body"], patch.sent)
        check("digest goes to the log topic, not the phone",
              patch.sent and patch.sent[0]["topic"] == "l", patch.sent)


def test_digest_reports_the_noise():
    with Patches() as patch:
        conn = new_state()
        clock = patch.clock
        for minute in range(120):
            cycle = mw.Cycle(BASE_CFG, conn)
            cycle.own("indexer:")  # a real check_health always owns its namespace
            if (minute // 20) % 2 == 0:
                cycle.add(mw.Finding("indexer:torrent9", "indexer:", "indexer-down", "medium",
                                     "Indexer failing: Torrent9", "Torrent9 is failing searches."))
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            clock.tick(60)
        check("digest-route incidents never push", not patch.sent, patch.sent)
        mw.cmd_digest(BASE_CFG, conn, dry=False, verbose=False)
        body = patch.sent[-1]["body"] if patch.sent else ""
        check("digest lists the flapping indexer", "Torrent9" in body, body)
        check("digest counts the episodes", "×3" in body or "×2" in body, body)


def test_indexer_flap_never_pages():
    """The regression test for the flood: 6h of one tracker flapping."""
    with Patches() as patch:
        conn = new_state()
        snap = snapshot()
        snap.indexers = [{"name": name, "enable": True}
                         for name in ("Torrent9", "The Pirate Bay", "Nyaa.si", "YTS", "nekoBT")]
        for minute in range(360):
            up = (minute // 20) % 2 == 0
            snap.health = {
                "prowlarr": [{"source": "Indexer", "type": "warning",
                              "message": "Indexer failures: Torrent9"}] if up else [],
                "radarr": [{"source": "IndexerStatusCheck", "type": "warning",
                            "message": "Indexers unavailable due to failures: Torrent9 (Prowlarr)"}] if up else [],
                "sonarr": [{"source": "IndexerStatusCheck", "type": "warning",
                            "message": "Indexers unavailable due to failures: Torrent9 (Prowlarr)"}] if up else [],
            }
            cycle = mw.Cycle(BASE_CFG, conn)
            mw.check_health(snap, cycle)
            mw.dispatch(BASE_CFG, conn, cycle, dry=False, verbose=False)
            patch.clock.tick(60)
        check("a flapping indexer pushes nothing at all", not patch.sent, patch.sent)
        rows = conn.execute("SELECT key, cls, route, flaps FROM incidents").fetchall()
        check("it is one incident, not one per arr",
              [row["key"] for row in rows] == ["indexer:torrent9"], [dict(r) for r in rows])
        check("its episodes are counted for the digest", rows and rows[0]["flaps"] >= 2,
              rows and rows[0]["flaps"])


def test_unreachable_arr_does_not_fake_a_dead_watchdog():
    """A collect failure is a NAS problem, not a watchdog problem."""
    conn = new_state()
    mw.kv_set(conn, "last_cycle", time.time())
    mw.kv_set(conn, "last_dispatch", time.time())
    mw.kv_set(conn, "last_ok", time.time())
    mw.kv_set(conn, "last_error", "radarr: connection refused")
    with Patches() as patch:
        mw.cmd_tripwire(BASE_CFG, conn, dry=False, verbose=False)
    check("fresh heartbeat means the tripwire stays quiet", not patch.sent, patch.sent)


if __name__ == "__main__":
    for name, function in sorted(globals().items()):
        if name.startswith("test_") and callable(function):
            function()
    print()
    if FAILURES:
        print(f"{len(FAILURES)} failure(s): {FAILURES}")
        sys.exit(1)
    print("all tests passed")

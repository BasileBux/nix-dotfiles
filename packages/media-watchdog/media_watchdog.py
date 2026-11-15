#!/usr/bin/env python3
"""media-watchdog — poll the family media stack (NAS arrs + genome qBittorrent)
and page the owner over ntfy when a download or a request goes wrong.

Design rules:
  * deterministic checks decide *whether* something is wrong; the LLM only
    rewrites the evidence into a readable message and is never on the critical
    path (template fallback, hard timeout, daily budget);
  * a finding has two independent axes: a *route* (where it goes: the phone,
    the daily digest, or only the events table) and a severity (how loud it is
    when it does go to the phone). Route is policy, not urgency;
  * an incident is not paged until it has been continuously present for its
    confirmation window, and is not cleared until it has been continuously
    absent; flapping produces one incident, not one notification per edge;
  * anything that is expected (film not released yet, arr auto-retrying a
    failed release, a single flaky indexer) must stay off the phone;
  * the one thing no check can report is "this is deliberate", so
    `snooze_until` takes the whole watcher off duty until it passes;
  * nothing pages on a fixed interval, not even the tripwire that watches the
    watchdog: it renotifies on the same schedule as an incident.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import signal
import sqlite3
import subprocess
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timezone

PRIORITY = {"low": 2, "medium": 3, "high": 4, "urgent": 5}
SEVERITY_RANK = {"low": 0, "medium": 1, "high": 2, "urgent": 3}

CLASS_TAGS = {
    "no-peers": "hourglass",
    "stalled": "hourglass_flowing_sand",
    "tracker-dead": "satellite",
    "torrent-error": "x",
    "paused": "pause_button",
    "import-blocked": "inbox_tray",
    "import-path": "file_folder",
    "download-failed": "x",
    "indexer-down": "mag",
    "indexer-all-down": "mag_right",
    "client-down": "electric_plug",
    "arr-unreachable": "skull",
    "disk-low": "minidisk",
    "health-other": "warning",
    "request-approval": "hourglass_flowing_sand",
    "request-not-in-arr": "link",
    "request-stalled": "mag_right",
    "request-failed": "x",
    "issue-created": "bust_in_silhouette",
    "self-stale": "skull",
    "self-config": "skull",
    "resolved": "white_check_mark",
    "digest": "bar_chart",
}

# Where each class goes and how patient it is. Everything the config does not
# override lands here; unknown classes are digest-only, never on the phone.
DEFAULT_ROUTE = "digest"
POLICY_DEFAULTS = {
    "indexer-down": {"route": "digest"},
    "indexer-all-down": {"route": "page", "severity": "high", "confirm_minutes": 45},
    "health-other": {"route": "digest", "severity": "low"},
    "disk-low": {"route": "page"},
    "arr-unreachable": {"route": "page", "severity": "urgent"},
    "client-down": {"route": "page", "severity": "urgent", "confirm_minutes": 15},
    "import-path": {"route": "page", "severity": "urgent"},
    "import-blocked": {"route": "page", "severity": "high", "confirm_minutes": 10, "agent": True},
    "download-failed": {"route": "page", "severity": "high", "agent": True},
    "torrent-error": {"route": "page", "severity": "urgent"},
    "paused": {"route": "digest"},
    "stalled": {"route": "page", "agent": True},
    "no-peers": {"route": "page", "severity": "high", "agent": True},
    "tracker-dead": {"route": "page", "severity": "high", "agent": True},
    "request-approval": {"route": "page", "severity": "medium"},
    "request-failed": {"route": "page", "severity": "high"},
    "request-not-in-arr": {"route": "page", "severity": "high", "agent": True},
    "request-stalled": {"route": "page", "severity": "high", "agent": True},
    "issue-created": {"route": "page", "severity": "urgent"},
    "self-stale": {"route": "page", "severity": "urgent"},
    "self-config": {"route": "page", "severity": "urgent"},
}


def class_policy(cfg, finding: "Finding") -> dict:
    """Merge defaults <- config policy <- the finding's own route override."""
    policy = dict(POLICY_DEFAULTS.get(finding.cls, {"route": DEFAULT_ROUTE}))
    policy.update((cfg.get("policy") or {}).get(finding.cls) or {})
    if finding.route:
        policy["route"] = finding.route
    policy.setdefault("route", DEFAULT_ROUTE)
    policy["severity"] = policy.get("severity") or finding.severity
    policy.setdefault("confirm_minutes", 0)
    policy.setdefault("confirm_cycles", 1)
    policy.setdefault("agent", False)
    if "renotify_hours" not in policy:
        schedule = (cfg.get("notify") or {}).get("renotify_hours") or {}
        policy["renotify_hours"] = list(schedule.get("page") or []) if policy["route"] == "page" else []
    return policy


def slug(value: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", value.lower()).strip("-")


def short_hash(value: str) -> str:
    return hashlib.sha1(value.encode("utf-8", "replace")).hexdigest()[:8]


def now() -> float:
    return time.time()


def iso_to_ts(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def human_age(seconds: float) -> str:
    seconds = max(0, int(seconds))
    if seconds < 90:
        return f"{seconds}s"
    if seconds < 5400:
        return f"{round(seconds / 60)} min"
    if seconds < 172800:
        return f"{seconds / 3600:.1f} h"
    return f"{seconds / 86400:.1f} d"


def clock(ts: float | None) -> str:
    if not ts:
        return "?"
    return datetime.fromtimestamp(ts).strftime("%H:%M")


def snooze_until(cfg) -> float:
    """Epoch at which a deliberate pause ends, 0 when the watcher is on duty.

    `snooze_until` covers the case nothing in the stack can report: the NAS is
    powered off on purpose. Polling it would only burn the cycle budget and
    invent a NAS-down incident every time, so the watcher stands down until the
    timestamp passes, then resumes on its own (naive timestamps are local time).
    """
    raw = str(cfg.get("snooze_until") or "").strip()
    if not raw:
        return 0.0
    stamp = iso_to_ts(raw)
    if stamp is None:
        print(f"media-watchdog: unparseable snooze_until={raw!r}, ignoring", file=sys.stderr)
        return 0.0
    return stamp


def snoozed(cfg) -> bool:
    return snooze_until(cfg) > now()


def human_bytes(value: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if abs(value) < 1024 or unit == "TiB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024
    return f"{value:.1f} TiB"


# --------------------------------------------------------------------------- io


class FetchError(Exception):
    pass


# Per-request budget. `fetch_json` retries once, so a host that blackholes its
# packets costs 2x this; the probes are run in parallel and the cycle has to
# reach dispatch well inside the unit's TimeoutStartSec, so this stays small.
REQUEST_TIMEOUT = 10.0


def fetch_json(url: str, headers: dict[str, str] | None = None, timeout: float | None = None):
    timeout = REQUEST_TIMEOUT if timeout is None else timeout
    last = None
    for attempt in range(2):
        try:
            request = urllib.request.Request(url, headers=headers or {})
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return json.loads(response.read().decode("utf-8", "replace"))
        except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError) as error:
            last = error
            if attempt == 0:
                time.sleep(1.5)
    raise FetchError(f"{url}: {last}")


def publish_ntfy(cfg, topic: str, title: str, body: str, priority: int, tags: list[str], click: str | None):
    headers = {
        "Title": title.encode("ascii", "replace").decode("ascii"),
        "Priority": str(priority),
        "Tags": ",".join(tags) if tags else "bell",
    }
    if click:
        headers["Click"] = click
    request = urllib.request.Request(
        f"{cfg['ntfy']['publish'].rstrip('/')}/{topic}",
        data=body.encode("utf-8"),
        headers=headers,
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=15) as response:
        return response.status


# ------------------------------------------------------------------- state db


SCHEMA = """
CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT);
CREATE TABLE IF NOT EXISTS watches (
    hash TEXT PRIMARY KEY,
    title TEXT,
    arr TEXT,
    item_id INTEGER,
    release TEXT,
    indexer TEXT,
    category TEXT,
    created REAL,
    due REAL,
    archived INTEGER DEFAULT 0
);
CREATE TABLE IF NOT EXISTS progress (
    hash TEXT PRIMARY KEY,
    sizeleft INTEGER,
    changed REAL
);
CREATE TABLE IF NOT EXISTS incidents (
    key TEXT PRIMARY KEY,
    namespace TEXT,
    cls TEXT,
    route TEXT,
    severity TEXT,
    title TEXT,
    first_seen REAL,
    last_seen REAL,
    present_streak INTEGER DEFAULT 1,
    absent_streak INTEGER DEFAULT 0,
    up_count INTEGER DEFAULT 1,
    flaps INTEGER DEFAULT 0,
    notified_at REAL,
    notify_count INTEGER DEFAULT 0,
    resolved_at REAL,
    explanation TEXT
);
CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ts REAL,
    kind TEXT,
    summary TEXT
);
"""

SCHEMA_VERSION = 2


def open_db(path: str) -> sqlite3.Connection:
    directory = os.path.dirname(path)
    if directory:
        os.makedirs(directory, exist_ok=True)
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout = 5000")
    conn.executescript(SCHEMA)
    version = int(kv_get(conn, "schema", "0") or 0)
    if version < SCHEMA_VERSION:
        # v1 tracked incidents in `alerts` with no route/debounce state; nothing
        # in it is worth migrating (a two-day-old history of flap noise).
        conn.execute("DROP TABLE IF EXISTS alerts")
        kv_set(conn, "schema", SCHEMA_VERSION)
        conn.commit()
    return conn


def kv_get(conn, key, default=None):
    row = conn.execute("SELECT v FROM kv WHERE k = ?", (key,)).fetchone()
    return row["v"] if row else default


def kv_set(conn, key, value):
    conn.execute(
        "INSERT INTO kv(k, v) VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
        (key, str(value)),
    )


def kv_incr(conn, key) -> int:
    value = int(kv_get(conn, key, "0") or 0) + 1
    kv_set(conn, key, value)
    return value


def log_event(conn, kind: str, summary: str):
    conn.execute("INSERT INTO events(ts, kind, summary) VALUES(?, ?, ?)", (now(), kind, summary))


# -------------------------------------------------------------------- findings


@dataclass
class Finding:
    key: str
    namespace: str
    cls: str
    severity: str
    title: str
    body: str
    click: str | None = None
    facts: dict = field(default_factory=dict)
    # None = take the route from policy; set to force a class onto another route
    # (an "all indexers down" is only worth a page when it blocks something).
    route: str | None = None


class Cycle:
    def __init__(self, cfg, conn):
        self.cfg = cfg
        self.conn = conn
        self.findings: dict[str, Finding] = {}
        self.namespaces: set[str] = set()
        self.notes: list[str] = []
        self.blocked = False  # something a human asked for is waiting


    def own(self, namespace: str):
        self.namespaces.add(namespace)

    def add(self, finding: Finding):
        self.own(finding.namespace)
        self.findings[finding.key] = finding

    def status(self, message: str):
        self.notes.append(message)


# --------------------------------------------------------------------- clients


class Arr:
    def __init__(self, name: str, cfg: dict):
        self.name = name
        self.cfg = cfg
        self.base = cfg["url"].rstrip("/")
        self.key = os.environ.get(cfg["api_key_env"], "").strip()
        if not self.key:
            raise FetchError(f"{name}: missing env {cfg['api_key_env']}")

    def get(self, path: str, **params):
        query = "&".join(f"{k}={v}" for k, v in params.items())
        url = f"{self.base}/api/v3/{path}" + (f"?{query}" if query else "")
        return fetch_json(url, {"X-Api-Key": self.key})

    def web(self, path: str = "") -> str:
        return self.cfg.get("web", self.base).rstrip("/") + path


class Prowlarr(Arr):
    def get(self, path: str, **params):
        query = "&".join(f"{k}={v}" for k, v in params.items())
        url = f"{self.base}/api/v1/{path}" + (f"?{query}" if query else "")
        return fetch_json(url, {"X-Api-Key": self.key})


class Seerr:
    def __init__(self, cfg: dict):
        self.cfg = cfg
        self.base = cfg["url"].rstrip("/")
        self.key = os.environ.get(cfg["api_key_env"], "").strip()

    def get(self, path: str, **params):
        query = "&".join(f"{k}={v}" for k, v in params.items())
        url = f"{self.base}/api/v1/{path}" + (f"?{query}" if query else "")
        return fetch_json(url, {"X-Api-Key": self.key})

    def web(self, path: str = "") -> str:
        return self.cfg.get("web", self.base).rstrip("/") + path


class Qbt:
    def __init__(self, cfg: dict):
        self.base = cfg["url"].rstrip("/")

    def get(self, path: str, **params):
        query = "&".join(f"{k}={v}" for k, v in params.items())
        url = f"{self.base}/api/v2/{path}" + (f"?{query}" if query else "")
        return fetch_json(url)

    def torrents(self):
        return self.get("torrents/info")

    def trackers(self, torrent_hash: str):
        return self.get("torrents/trackers", hash=torrent_hash)


# ---------------------------------------------------------------- shared state


class Snapshot:
    """Everything one cycle collected, so checks stay free of HTTP calls."""

    def __init__(self):
        self.arrs: dict[str, Arr] = {}
        self.queue: dict[str, list[dict]] = {}
        self.history: dict[str, dict[str, list[str]]] = {}
        self.history_records: dict[str, list[dict]] = {}
        self.items: dict[str, dict] = {}  # arr -> {id: item}
        self.by_tmdb: dict[int, dict] = {}
        self.by_tvdb: dict[int, dict] = {}
        self.torrents: dict[str, dict] = {}
        self.rootfolder_free: dict[str, int] = {}
        self.health: dict[str, list[dict]] = {}
        self.indexers: list[dict] = []
        self.prowlarr_web: str | None = None
        self.downloads_free: int | None = None


def collect(snap: Snapshot, cfg, arrs, prowlarr, seerr, qbt):
    snap.arrs = arrs

    if qbt is not None:
        for torrent in qbt.torrents():
            snap.torrents[torrent["hash"].lower()] = torrent

    for name, arr in arrs.items():
        snap.health[name] = arr.get("health")
        records = arr.get("queue", pageSize=100, includeUnknownSeriesItems="true",
                          includeUnknownMovieItems="true")["records"]
        snap.queue[name] = records
        history = arr.get("history", pageSize=60, sortKey="date", sortDirection="descending")["records"]
        snap.history_records[name] = history
        index: dict[str, list[str]] = {}
        for record in history:
            download_id = (record.get("downloadId") or "").lower()
            if download_id:
                index.setdefault(download_id, []).append(record.get("eventType", "?"))
        snap.history[name] = index
        items = arr.get("movie") if name == "radarr" else arr.get("series")
        snap.items[name] = {item["id"]: item for item in items}
        for item in items:
            if item.get("tmdbId"):
                snap.by_tmdb[item["tmdbId"]] = item | {"_arr": name}
            if item.get("tvdbId"):
                snap.by_tvdb[item["tvdbId"]] = item | {"_arr": name}
        try:
            for folder in arr.get("rootfolder"):
                snap.rootfolder_free[folder["path"]] = folder.get("freeSpace") or 0
        except FetchError:
            pass

    if prowlarr is not None:
        # The enabled-indexer list is what makes "every indexer is down"
        # decidable, so it is worth the one extra call per cycle.
        try:
            snap.indexers = [
                {"name": entry.get("name") or "?", "enable": entry.get("enable", True)}
                for entry in prowlarr.get("indexer")
            ]
        except FetchError:
            snap.indexers = []
        snap.prowlarr_web = prowlarr.web("/settings/indexers")
        try:
            snap.health["prowlarr"] = prowlarr.get("health")
        except FetchError:
            # check_reachability owns "prowlarr is gone"; a synthetic health
            # entry here would only be reclassified as an unreadable warning.
            snap.health["prowlarr"] = []

    if cfg.get("downloads_dir"):
        try:
            stats = os.statvfs(cfg["downloads_dir"])
            snap.downloads_free = stats.f_bavail * stats.f_frsize
        except OSError:
            snap.downloads_free = None


# ------------------------------------------------------------------- checks


BENIGN_HEALTH = (
    "new update is available",
    "update is available",
)

INDEXER_ALL_DOWN_MARKERS = (
    "all search-capable indexers",
    "all indexers",
    "no indexers",
    "no indexer",
)


def is_benign_health(message: str) -> bool:
    text = message.lower()
    return any(marker in text for marker in BENIGN_HEALTH)


def parse_indexer_names(message: str) -> tuple[list[str], bool]:
    """Extract (indexer names, all_down) from an arr health message.

    The arrs report indexer trouble as `<label>: <name>[, <name>]`, where the
    label differs per service ("Indexers unavailable due to failures" for
    radarr/sonarr, "Indexer failures" for prowlarr).
    """
    text = message.strip()
    prefix, sep, rest = text.partition(":")
    if sep and len(prefix) <= 60 and "indexer" in prefix.lower():
        text = rest.strip()
    lowered = text.lower()
    if any(marker in lowered for marker in INDEXER_ALL_DOWN_MARKERS):
        return [], True
    names = []
    for chunk in re.split(r"[,;]", text):
        name = chunk.strip().strip(".").strip()
        if any(marker in name.lower() for marker in ("due to", "failure", "indexer")):
            continue
        name = re.sub(r"\s*\((prowlarr|jackett|sonarr|radarr)\)\s*$", "", name, flags=re.I)
        name = name.strip("'").strip('"').strip()
        if name and len(name) <= 60:
            names.append(name)
    return names, False


def classify_health_message(source: str, message: str) -> tuple[str, str]:
    text = f"{source} {message}".lower()
    if "indexer" in text and ("unavailable" in text or "fail" in text):
        return "indexer-down", "medium"
    if "download client" in text or "qbittorrent" in text or "unable to communicate" in text:
        return "client-down", "urgent"
    if "remote path" in text or "not accessible" in text or "does not exist" in text:
        return "import-path", "urgent"
    if "free space" in text or "disk" in text:
        return "disk-low", "urgent"
    return "health-other", "medium"


def pipeline_blocked(snap: Snapshot, cycle: Cycle) -> bool:
    """Is anything a human asked for actually stuck behind this?"""
    if cycle.blocked:
        return True
    fam = set(cycle.cfg["qbittorrent"]["categories"])
    for records in snap.queue.values():
        for record in records:
            torrent = snap.torrents.get((record.get("downloadId") or "").lower())
            if torrent is None or torrent.get("category") in fam:
                return True
    return cycle.conn.execute("SELECT 1 FROM watches WHERE archived = 0 LIMIT 1").fetchone() is not None


def check_health(snap: Snapshot, cycle: Cycle):
    cycle.own("health:")
    cycle.own("indexer:")
    down: dict[str, str] = {}
    down_sources: dict[str, set[str]] = {}
    all_down_sources: list[str] = []
    for name, entries in snap.health.items():
        for entry in entries or []:
            if entry.get("type") not in ("warning", "error"):
                continue
            message = (entry.get("message") or "").strip()
            source = entry.get("source") or name
            if is_benign_health(message):
                cycle.add(
                    Finding(
                        key=f"health:{name}:update",
                        namespace="health:",
                        cls="health-other",
                        severity="low",
                        title=f"{name} wants an update",
                        body=message,
                        facts={"arr": name, "message": message},
                    )
                )
                continue
            cls, severity = classify_health_message(source, message)
            if cls == "indexer-down":
                names, all_down = parse_indexer_names(message)
                if all_down:
                    all_down_sources.append(name)
                    continue
                if not names:
                    # Unparseable wording: keep it visible in the digest rather
                    # than guessing which indexer the arr meant.
                    cycle.add(
                        Finding(
                            key=f"health:{name}:indexer-down:{short_hash(message)}",
                            namespace="health:",
                            cls="indexer-down",
                            severity="medium",
                            title=f"{name}: indexer warnings",
                            body=message,
                            facts={"arr": name, "source": source, "message": message},
                        )
                    )
                    continue
                for display in names:
                    down.setdefault(slug(display), display)
                    down_sources.setdefault(slug(display), set()).add(name)
                continue
            cycle.add(
                Finding(
                    key=f"health:{name}:{cls}:{short_hash(message)}",
                    namespace="health:",
                    cls=cls,
                    severity=severity,
                    title=f"{name}: {cls}",
                    body=message,
                    click=snap.arrs[name].web() if name in snap.arrs else None,
                    facts={"arr": name, "source": source, "message": message},
                )
            )

    # One incident per indexer, whatever the number of arrs that noticed it.
    for norm, display in sorted(down.items()):
        sources = sorted(down_sources.get(norm, []))
        cycle.add(
            Finding(
                key=f"indexer:{norm}",
                namespace="indexer:",
                cls="indexer-down",
                severity="medium",
                title=f"Indexer failing: {display}",
                body=f"{display} is failing searches in {', '.join(sources)}.",
                click=snap.prowlarr_web,
                facts={"indexer": display, "sources": sources},
            )
        )

    enabled = [entry["name"] for entry in snap.indexers if entry.get("enable", True)]
    everything_down = bool(all_down_sources) or (
        bool(enabled) and all(slug(name) in down for name in enabled)
    )
    if everything_down:
        blocked = pipeline_blocked(snap, cycle)
        cycle.add(
            Finding(
                key="indexer:all",
                namespace="indexer:",
                cls="indexer-all-down",
                severity="high",
                title="No indexer can be searched",
                body=(
                    f"{len(down) or 'All'} of {len(enabled) or '?'} enabled indexers are failing. "
                    + ("There is a download or request waiting on them." if blocked
                       else "Nothing is waiting on them right now.")
                ),
                click=snap.prowlarr_web,
                route="page" if blocked else "digest",
                facts={"indexers": sorted(down.values()), "enabled": len(enabled), "blocked": blocked},
            )
        )


def check_disk(snap: Snapshot, cycle: Cycle, cfg):
    cycle.own("disk:")
    warn, urgent = cfg["thresholds"]["disk_warn_gib"], cfg["thresholds"]["disk_urgent_gib"]
    for path, free in snap.rootfolder_free.items():
        gib = free / 1024**3
        if gib < warn:
            cycle.add(
                Finding(
                    key=f"disk:{path}",
                    namespace="disk:",
                    cls="disk-low",
                    severity="urgent" if gib < urgent else "medium",
                    title=f"Library disk low ({gib:.0f} GiB left)",
                    body=f"{path} on the NAS has {human_bytes(free)} free.",
                    facts={"path": path, "free_gib": round(gib, 1)},
                )
            )
    if snap.downloads_free is not None:
        gib = snap.downloads_free / 1024**3
        if gib < warn:
            cycle.add(
                Finding(
                    key=f"disk:{cfg['downloads_dir']}",
                    namespace="disk:",
                    cls="disk-low",
                    severity="urgent" if gib < urgent else "medium",
                    title=f"Download disk low ({gib:.0f} GiB left)",
                    body=f"{cfg['downloads_dir']} on genome has {human_bytes(snap.downloads_free)} free.",
                    facts={"path": cfg["downloads_dir"], "free_gib": round(gib, 1)},
                )
            )


def flatten_messages(record: dict) -> list[str]:
    messages = []
    for status in record.get("statusMessages") or []:
        for message in status.get("messages") or []:
            if message:
                messages.append(message)
    if record.get("errorMessage"):
        messages.append(record["errorMessage"])
    return messages


def classify_import(messages: list[str]) -> tuple[str, str]:
    text = " ".join(messages).lower()
    if "no files found" in text or "eligible for import" in text:
        return "import-blocked", "high"
    if "not accessible" in text or "does not exist" in text or "no such file" in text:
        return "import-path", "urgent"
    if "no connections" in text or "stalled" in text:
        return "no-peers", "high"
    if "free space" in text or "disk" in text:
        return "disk-low", "urgent"
    return "import-blocked", "high"


def check_queue(snap: Snapshot, cycle: Cycle, cfg):
    cycle.own("import:")
    pending_minutes = cfg["thresholds"]["import_pending_minutes"]
    fam = set(cfg["qbittorrent"]["categories"])
    for name, records in snap.queue.items():
        arr = snap.arrs[name]
        for record in records:
            torrent_hash = (record.get("downloadId") or "").lower()
            torrent = snap.torrents.get(torrent_hash)
            if torrent and torrent.get("category") not in fam:
                continue  # someone else's download in the same client
            messages = flatten_messages(record)
            state = record.get("trackedDownloadState") or ""
            status = record.get("trackedDownloadStatus") or ""
            added = iso_to_ts(record.get("added"))
            age = now() - added if added else 0
            title = record.get("title") or "?"
            item = snap.items.get(name, {}).get(record.get("movieId") or record.get("seriesId") or -1)
            click = arr.web(f"/movie/{record['movieId']}" if name == "radarr" and record.get("movieId")
                            else f"/series/{record['seriesId']}" if record.get("seriesId") else "")
            if messages or status in ("warning", "error"):
                cls, severity = classify_import(messages)
                cycle.add(
                    Finding(
                        key=f"import:{name}:{torrent_hash or title}",
                        namespace="import:",
                        cls=cls,
                        severity=severity,
                        title=f"{name}: {cls}",
                        body=f"{title}\n" + "\n".join(messages[:3]),
                        click=click,
                        facts={
                            "arr": name,
                            "release": title,
                            "item": item.get("title") if item else None,
                            "tracked_state": state,
                            "tracked_status": status,
                            "messages": messages[:3],
                            "age": human_age(age),
                            "qbt_state": torrent.get("state") if torrent else None,
                        },
                    )
                )
            elif state == "importPending" and age / 60 >= pending_minutes:
                cycle.add(
                    Finding(
                        key=f"import:{name}:{torrent_hash or title}",
                        namespace="import:",
                        cls="import-blocked",
                        severity="high",
                        title=f"{name}: import stuck",
                        body=f"{title}\nDownload finished {human_age(age)} ago but is still waiting to import.",
                        click=click,
                        facts={
                            "arr": name,
                            "release": title,
                            "item": item.get("title") if item else None,
                            "tracked_state": state,
                            "age": human_age(age),
                            "qbt_state": torrent.get("state") if torrent else None,
                        },
                    )
                )
            elif record.get("status") == "failed" or state in ("failedPending", "failed"):
                cycle.add(
                    Finding(
                        key=f"import:{name}:{torrent_hash or title}",
                        namespace="import:",
                        cls="download-failed",
                        severity="high",
                        title=f"{name}: download failed",
                        body=f"{title}\n" + ("\n".join(messages[:3]) if messages else "Download client reported failure."),
                        click=click,
                        facts={"arr": name, "release": title, "tracked_state": state},
                    )
                )


WATCH_STATE_DEAD = {"error", "missingFiles"}
WATCH_STATE_PAUSED = {"pausedDL", "stoppedDL"}
WATCH_STATE_DONE = {"uploading", "stalledUP", "queuedUP", "pausedUP", "stoppedUP", "forcedUP"}
WATCH_STATE_LIVE = {"downloading", "forcedDL", "metaDL", "queuedDL", "checkingDL", "stalledDL", "allocating", "checkingResumeData"}


def register_watches(snap: Snapshot, cycle: Cycle, cfg):
    """History grabs + anything currently sitting in the fam-* categories."""
    cycle.own("watch:")
    delay = cfg["thresholds"]["check_delay_s"]
    inserted = 0
    for name, arr in snap.arrs.items():
        cursor_key = f"cursor:{name}"
        history = snap.history_records.get(name, [])
        newest = max((record["id"] for record in history), default=0)
        if kv_get(cycle.conn, cursor_key) is None:
            kv_set(cycle.conn, cursor_key, newest)
            continue
        cursor = int(kv_get(cycle.conn, cursor_key, "0"))
        for record in sorted(history, key=lambda r: r["id"]):
            if record["id"] <= cursor or record.get("eventType") != "grabbed":
                continue
            torrent_hash = (record.get("downloadId") or "").lower()
            if not torrent_hash:
                continue
            torrent = snap.torrents.get(torrent_hash)
            if torrent is None:
                continue
            item = snap.items.get(name, {}).get(record.get("movieId") or record.get("seriesId") or -1)
            release = record.get("sourceTitle") or torrent.get("name") or "?"
            inserted += cycle.conn.execute(
                "INSERT OR IGNORE INTO watches(hash, title, arr, item_id, release, indexer, category, created, due)"
                " VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    torrent_hash,
                    item.get("title") if item else torrent.get("name"),
                    name,
                    record.get("movieId") or record.get("seriesId"),
                    release,
                    (record.get("data") or {}).get("indexer"),
                    torrent.get("category"),
                    now(),
                    now() + delay,
                ),
            ).rowcount
            if inserted:
                log_event(cycle.conn, "grab", f"{name}: {item.get('title') if item else release}")
        kv_set(cycle.conn, cursor_key, newest)

    fam = set(cfg["qbittorrent"]["categories"])
    for torrent_hash, torrent in snap.torrents.items():
        if torrent.get("category") not in fam:
            continue
        cycle.conn.execute(
            "INSERT OR IGNORE INTO watches(hash, title, arr, item_id, release, indexer, category, created, due)"
            " VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (torrent_hash, torrent.get("name"), None, None, torrent.get("name"), None,
             torrent.get("category"), now(), now() + delay),
        )


def evaluate_watch(snap: Snapshot, cycle: Cycle, cfg, watch: sqlite3.Row, qbt: Qbt):
    torrent_hash = watch["hash"]
    torrent = snap.torrents.get(torrent_hash)
    label = watch["title"] or (torrent or {}).get("name") or torrent_hash[:8]
    age = now() - (watch["created"] or now())
    threshold = cfg["thresholds"]

    if torrent is None:
        events = []
        for name in snap.arrs:
            events.extend(snap.history.get(name, {}).get(torrent_hash, []))
        if "downloadFailed" in events:
            return Finding(
                key=f"watch:{torrent_hash}",
                namespace="watch:",
                cls="download-failed",
                severity="high",
                title=f"Download failed: {label}",
                body="The download client dropped it and the arr marked it as failed.",
                facts={"release": watch["release"], "state": "removed-from-client", "age": human_age(age)},
            ), "archive"
        if "downloadFolderImported" in events or age > 3600:
            return None, "archive"
        return None, None

    state = torrent.get("state") or ""
    progress = torrent.get("progress") or 0
    sizeleft = torrent.get("sizeleft") or 0
    seeds = torrent.get("num_seeds") or 0
    swarm = torrent.get("num_complete") or 0
    speed = torrent.get("dlspeed") or 0
    category = torrent.get("category")

    if state in WATCH_STATE_DONE or progress >= 1:
        if age > 2 * 3600 and torrent_hash not in {r.get("downloadId", "").lower()
                                                   for recs in snap.queue.values() for r in recs}:
            return None, "archive"
        return None, None

    if state in WATCH_STATE_DEAD:
        return Finding(
            key=f"watch:{torrent_hash}",
            namespace="watch:",
            cls="torrent-error",
            severity="urgent",
            title=f"Torrent error: {label}",
            body=f"qBittorrent reports '{state}' for this download.",
            facts={"release": watch["release"], "state": state, "progress": progress, "age": human_age(age),
                   "category": category},
        ), None

    if state in WATCH_STATE_PAUSED:
        return Finding(
            key=f"watch:{torrent_hash}",
            namespace="watch:",
            cls="paused",
            severity="medium",
            title=f"Paused: {label}",
            body=f"The download is paused at {progress * 100:.0f}% ({state}).",
            facts={"release": watch["release"], "state": state, "progress": progress, "age": human_age(age)},
        ), None

    if progress == 0 and (swarm == 0 or seeds == 0) and age >= threshold["check_delay_s"]:
        tracker_statuses = []
        try:
            tracker_statuses = [t.get("status") for t in qbt.trackers(torrent_hash)
                                if t.get("tier") is not None]
        except FetchError:
            pass
        if tracker_statuses and all(status in (1, 4) for status in tracker_statuses):
            message = "All trackers report failure, so no peers can be found."
            cls = "tracker-dead"
        else:
            message = f"No peers: {seeds} connected, {swarm} in swarm, {human_bytes(speed)}/s."
            cls = "no-peers"
        return Finding(
            key=f"watch:{torrent_hash}",
            namespace="watch:",
            cls=cls,
            severity="high",
            title=f"Stalled at 0%: {label}",
            body=message,
            facts={
                "release": watch["release"],
                "title": label,
                "indexer": watch["indexer"],
                "arr": watch["arr"],
                "category": category,
                "state": state,
                "seeds_connected": seeds,
                "seeds_in_swarm": swarm,
                "speed": speed,
                "age": human_age(age),
                "trackers": len(tracker_statuses),
            },
        ), None

    stalled_minutes = threshold["stall_minutes"]
    last = cycle.conn.execute("SELECT sizeleft, changed FROM progress WHERE hash = ?", (torrent_hash,)).fetchone()
    if last is None or last["sizeleft"] != sizeleft:
        cycle.conn.execute(
            "INSERT INTO progress(hash, sizeleft, changed) VALUES(?, ?, ?)"
            " ON CONFLICT(hash) DO UPDATE SET sizeleft = excluded.sizeleft, changed = excluded.changed",
            (torrent_hash, sizeleft, now()),
        )
        last = None
    stalled_for = (now() - last["changed"]) if last else 0

    if state == "stalledDL" or (stalled_for >= stalled_minutes * 60 and state in WATCH_STATE_LIVE):
        return Finding(
            key=f"watch:{torrent_hash}",
            namespace="watch:",
            cls="stalled",
            severity="high" if speed == 0 else "medium",
            title=f"Stalled at {progress * 100:.0f}%: {label}",
            body=(
                f"No progress for {human_age(stalled_for)} at {human_bytes(speed)}/s "
                f"({seeds} seeds, {swarm} in swarm)."
            ),
            facts={
                "release": watch["release"],
                "title": label,
                "indexer": watch["indexer"],
                "arr": watch["arr"],
                "state": state,
                "progress": round(progress, 3),
                "stalled_for": human_age(stalled_for),
                "speed": speed,
                "seeds_connected": seeds,
                "seeds_in_swarm": swarm,
            },
        ), None

    return None, None


def check_watches(snap: Snapshot, cycle: Cycle, cfg, qbt: Qbt):
    cycle.own("watch:")
    rows = cycle.conn.execute("SELECT * FROM watches WHERE archived = 0").fetchall()
    for watch in rows:
        if (watch["due"] or 0) > now():
            continue
        finding, action = evaluate_watch(snap, cycle, cfg, watch, qbt)
        if finding:
            cycle.add(finding)
        if action == "archive":
            torrent = snap.torrents.get(watch["hash"])
            if torrent and (torrent.get("progress") or 0) >= 1:
                log_event(cycle.conn, "import", f"{watch['title'] or watch['hash'][:8]}")
            cycle.conn.execute("UPDATE watches SET archived = 1 WHERE hash = ?", (watch["hash"],))
            cycle.conn.execute("DELETE FROM progress WHERE hash = ?", (watch["hash"],))
    cycle.conn.execute("DELETE FROM watches WHERE archived = 1 AND created < ?", (now() - 7 * 86400,))


def arr_item_for(request: dict, snap: Snapshot):
    media = request.get("media") or {}
    if media.get("mediaType") == "movie" and media.get("tmdbId"):
        return snap.by_tmdb.get(media["tmdbId"]), "radarr"
    if media.get("mediaType") == "tv" and media.get("tvdbId"):
        return snap.by_tvdb.get(media["tvdbId"]), "sonarr"
    return None, None


def request_title(request: dict, item) -> str:
    if item and item.get("title"):
        return item["title"]
    media = request.get("media") or {}
    return f"{media.get('mediaType', 'item')} {media.get('tmdbId') or media.get('tvdbId')}"


def check_requests(snap: Snapshot, cycle: Cycle, cfg, seerr: Seerr):
    cycle.own("request:")
    threshold = cfg["thresholds"]
    # 12h of "released, monitored, nothing grabbed" is the point where the stack
    # is silently not doing its job, which is exactly what deserves a page.
    stalled_hours = threshold.get("stalled_pipeline_hours", 12)
    requests = seerr.get("request", take=50, sort="added", sortDirection="desc")["results"]
    waiting: list[str] = []
    for request in requests:
        status = request.get("status")
        media = request.get("media") or {}
        created = iso_to_ts(request.get("createdAt")) or now()
        age = now() - created
        who = (request.get("requestedBy") or {}).get("displayName") or "someone"
        item, arr_name = arr_item_for(request, snap)
        title = request_title(request, item)
        link = seerr.web(f"/{'movie' if media.get('mediaType') == 'movie' else 'tv'}/{media.get('tmdbId') or media.get('tvdbId')}")

        if status == 1 and age >= threshold["pending_approval_hours"] * 3600:
            cycle.add(
                Finding(
                    key=f"request:{request['id']}",
                    namespace="request:",
                    cls="request-approval",
                    severity="medium",
                    title=f"Waiting for your approval: {title}",
                    body=f"{who} asked for {title} {human_age(age)} ago. Nobody can watch it until it is approved.",
                    click=link,
                    facts={"title": title, "requested_by": who, "age": human_age(age), "state": "pending-approval"},
                )
            )
            continue

        if status == 4:
            cycle.add(
                Finding(
                    key=f"request:{request['id']}",
                    namespace="request:",
                    cls="request-failed",
                    severity="high",
                    title=f"Request failed: {title}",
                    body=f"{who}'s request could not be sent to the arr.",
                    click=link,
                    facts={"title": title, "requested_by": who, "state": "failed"},
                )
            )
            continue

        if status != 2 or media.get("status") not in (2, 3):
            continue

        if item is None:
            if age >= threshold["not_in_arr_minutes"] * 60:
                cycle.add(
                    Finding(
                        key=f"request:{request['id']}",
                        namespace="request:",
                        cls="request-not-in-arr",
                        severity="medium",
                        title=f"Not handed to {arr_name}: {title}",
                        body=(
                            f"{who}'s request was approved {human_age(age)} ago but {arr_name} has no record of it. "
                            "The Seerr to arr connection is probably broken."
                        ),
                        click=link,
                        facts={"title": title, "requested_by": who, "age": human_age(age),
                               "arr": arr_name, "state": "missing-in-arr"},
                    )
                )
            continue

        if item.get("hasFile") or (item.get("statistics") or {}).get("episodeFileCount"):
            continue
        if media.get("mediaType") == "movie":
            if not item.get("isAvailable"):
                release = item.get("inCinemas") or item.get("digitalRelease") or ""
                waiting.append(f"{title} (waiting for release{', ' + release[:10] if release else ''})")
                continue  # not released yet: silent on purpose
        else:
            if ((item.get("statistics") or {}).get("totalEpisodeCount") or 0) == 0:
                continue  # nothing has aired yet

        # Released and missing: the arr is (or should be) searching for it, so
        # indexer health matters again.
        cycle.blocked = True
        if age >= stalled_hours * 3600:
            waiting.append(f"{title} (no file after {human_age(age)})")
            cycle.add(
                Finding(
                    key=f"request:{request['id']}",
                    namespace="request:",
                    cls="request-stalled",
                    severity="high",
                    title=f"Nothing downloaded: {title}",
                    body=(
                        f"Released and monitored in {arr_name} for {human_age(age)}, still no file. "
                        "The pipeline is not doing its job: failing indexers, or a quality profile nothing matches."
                    ),
                    click=link,
                    facts={"title": title, "requested_by": who, "age": human_age(age), "arr": arr_name,
                           "movie_status": item.get("status")},
                )
            )
        else:
            waiting.append(f"{title} (no file yet, {human_age(age)})")
    kv_set(cycle.conn, "waiting", json.dumps(waiting[:5]))


def check_issues(cycle: Cycle, cfg, seerr: Seerr):
    cycle.own("issue:")
    try:
        issues = seerr.get("issue", take=20, sort="added")["results"]
    except FetchError:
        return
    for issue in issues:
        if issue.get("status") != 1:
            continue
        who = (issue.get("createdBy") or {}).get("displayName") or "someone"
        media = issue.get("media") or {}
        cycle.add(
            Finding(
                key=f"issue:{issue['id']}",
                namespace="issue:",
                cls="issue-created",
                severity="urgent",
                title=f"{who} reported a problem",
                body=(
                    f"{issue.get('issueType')} report on {media.get('mediaType', 'item')} "
                    f"{media.get('tmdbId') or media.get('tvdbId')}"
                    + (f" S{issue.get('problemSeason')}E{issue.get('problemEpisode')}" if issue.get("problemSeason") else "")
                    + "".join(f"\n{comment.get('message')}" for comment in (issue.get("comments") or [])[:2])
                ),
                click=seerr.web("/issues"),
                facts={"requested_by": who, "issue_type": issue.get("issueType"),
                       "comments": [c.get("message") for c in (issue.get("comments") or [])[:2]]},
            )
        )


def probe_all(endpoints: dict[str, callable]) -> dict[str, "FetchError"]:
    """Run every reachability probe at once; HTTP only, no DB access.

    Sequentially, five dead endpoints cost five full timeouts, which is how a
    powered-off NAS used to overrun the service timeout and starve dispatch.
    """
    errors: dict[str, FetchError] = {}

    def probe(name, function):
        try:
            function()
            return name, None
        except FetchError as error:
            return name, error

    if not endpoints:
        return errors
    with ThreadPoolExecutor(max_workers=len(endpoints)) as pool:
        for name, error in pool.map(lambda item: probe(*item), endpoints.items()):
            if error is not None:
                errors[name] = error
    return errors


def check_reachability(cycle: Cycle, cfg, endpoints: dict[str, callable]):
    cycle.own("reach:")
    ok = []
    errors = probe_all(endpoints)
    for name in endpoints:
        error = errors.get(name)
        if error is None:
            kv_set(cycle.conn, f"fail:{name}", 0)
            ok.append(name)
            continue
        failures = kv_incr(cycle.conn, f"fail:{name}")
        if failures >= cfg["thresholds"]["arr_unreachable_after"]:
            cycle.add(
                Finding(
                    key=f"reach:{name}",
                    namespace="reach:",
                    cls="arr-unreachable",
                    severity="urgent",
                    title=f"{name} is unreachable",
                    body=f"{failures} failed polls in a row. Last error: {error}",
                    facts={"service": name, "failures": failures, "error": str(error)},
                )
            )
    return ok


# ------------------------------------------------------------------ dispatch


def agent_budget_left(conn, cfg) -> bool:
    day = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    used = int(kv_get(conn, f"agent:{day}", "0") or 0)
    return used < cfg["agent"]["daily_budget"]


def explain(cfg, conn, finding: Finding, policy: dict, dry: bool) -> str | None:
    # The template is already a complete sentence about a known failure mode, so
    # the agent is an opt-in per class and never on the informational routes.
    if dry or not policy.get("agent") or policy["route"] != "page":
        return None
    if not cfg["agent"].get("enable") or not agent_budget_left(conn, cfg):
        return None
    prompt = (
        "You write short push notifications for the owner of a home media server.\n"
        "Facts about the incident (JSON):\n"
        f"{json.dumps({'class': finding.cls, 'title': finding.title, **finding.facts}, ensure_ascii=False)}\n\n"
        "Write at most 3 lines, 45 words total, plain text, no markdown, no emoji:\n"
        "line 1: what is wrong, concretely;\n"
        "line 2: the most likely cause;\n"
        "line 3: the single next action you would take (a click path).\n"
        "English, no greeting, no signature, output only those lines."
    )
    env = dict(os.environ, PI_SKIP_VERSION_CHECK="1", HOME=os.environ.get("STATE_DIRECTORY", "/tmp"))
    try:
        result = subprocess.run(
            ["pi", "-p", "--no-tools", "--no-extensions", "--no-skills", "--no-session",
             "--no-context-files", "--model", cfg["agent"]["model"], prompt],
            capture_output=True, text=True, timeout=cfg["agent"]["timeout"], env=env,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    text = (result.stdout or "").strip()
    if result.returncode != 0 or len(text) < 20:
        return None
    day = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    kv_incr(conn, f"agent:{day}")
    return text[:800]


def compose(finding: Finding, explanation: str | None) -> str:
    if not explanation:
        return finding.body.strip()
    # The title already names the incident; keep only the release name as
    # context instead of repeating the templated body.
    release = finding.facts.get("release")
    if release and release.lower() not in explanation.lower():
        return f"{explanation}\n\n{release}"
    return explanation


def clamp_title(title: str, limit: int = 60) -> str:
    return title if len(title) <= limit else title[: limit - 3] + "..."


def dispatch(cfg, conn, cycle: Cycle, dry: bool, verbose: bool):
    """Fold this cycle into the incident table, then push what policy allows.

    Every decision here is per incident, not per cycle: presence has to survive
    the confirmation window before the first push, absence has to survive the
    clearing window before the incident closes, and clearing is never a push of
    its own (the digest reports it).
    """
    stamp = now()
    clear_seconds = (cfg["thresholds"].get("clear_minutes") or 15) * 60
    batches: dict[str, list[tuple[sqlite3.Row, Finding, dict]]] = {}

    for key, finding in cycle.findings.items():
        policy = class_policy(cfg, finding)
        finding.severity = policy["severity"]
        row = conn.execute("SELECT * FROM incidents WHERE key = ?", (key,)).fetchone()
        previous_route = row["route"] if row else None
        reopened = row is not None and (row["resolved_at"] is not None or row["cls"] != finding.cls)
        if row is None:
            conn.execute(
                "INSERT INTO incidents(key, namespace, cls, route, severity, title, first_seen, last_seen,"
                " present_streak, absent_streak, up_count, flaps, notify_count)"
                " VALUES(?, ?, ?, ?, ?, ?, ?, ?, 1, 0, 1, 0, 0)",
                (key, finding.namespace, finding.cls, policy["route"], policy["severity"],
                 finding.title, stamp, stamp),
            )
        elif reopened:
            conn.execute(
                "UPDATE incidents SET first_seen = ?, last_seen = ?, present_streak = 1, absent_streak = 0,"
                " up_count = 1, flaps = flaps + ?, notified_at = NULL, notify_count = 0,"
                " resolved_at = NULL, explanation = NULL, namespace = ?, cls = ?, route = ?, severity = ?,"
                " title = ? WHERE key = ?",
                (stamp, stamp, 1 if row["resolved_at"] is not None else 0, finding.namespace,
                 finding.cls, policy["route"], policy["severity"], finding.title, key),
            )
        else:
            conn.execute(
                "UPDATE incidents SET last_seen = ?, present_streak = present_streak + 1, absent_streak = 0,"
                " up_count = up_count + 1, namespace = ?, cls = ?, route = ?, severity = ?, title = ?"
                " WHERE key = ?",
                (stamp, finding.namespace, finding.cls, policy["route"], policy["severity"],
                 finding.title, key),
            )
        row = conn.execute("SELECT * FROM incidents WHERE key = ?", (key,)).fetchone()

        if policy["route"] == "quiet":
            continue
        if policy["route"] == "digest":
            # Silence, but the digest needs to know it happened.
            if row["notified_at"] is None:
                conn.execute("UPDATE incidents SET notified_at = ?, notify_count = 1 WHERE key = ?",
                             (stamp, key))
                log_event(conn, "notice", f"{finding.cls}: {finding.title}")
            continue

        ready = (
            row["present_streak"] >= policy["confirm_cycles"]
            and stamp - (row["first_seen"] or stamp) >= policy["confirm_minutes"] * 60
        )
        if not ready:
            continue
        # An escalation from "recorded" to "page" is a new thing to say, not a
        # renotification of something already pushed.
        notified = row["notified_at"] if previous_route == policy["route"] else None
        if notified is None:
            batches.setdefault(finding.cls, []).append((row, finding, policy))
            continue
        schedule = policy.get("renotify_hours") or []
        step = (row["notify_count"] or 0) - 1
        if 0 <= step < len(schedule) and stamp - notified >= schedule[step] * 3600:
            batches.setdefault(finding.cls, []).append((row, finding, policy))

    # One push per class per cycle: three arrs noticing the same thing, or three
    # blocked imports, are still one event for the person holding the phone.
    for cls, items in batches.items():
        severity = max((policy["severity"] for _, _, policy in items),
                       key=lambda value: SEVERITY_RANK.get(value, 1))
        if len(items) == 1:
            row, finding, policy = items[0]
            explanation = row["explanation"] or explain(cfg, conn, finding, policy, dry)
            if explanation and not row["explanation"] and not dry:
                conn.execute("UPDATE incidents SET explanation = ? WHERE key = ?", (explanation, finding.key))
            title = clamp_title(finding.title)
            body = compose(finding, explanation)
            click = finding.click
        else:
            title = clamp_title(f"{len(items)} × {cls.replace('-', ' ')}")
            body = "\n".join(f"- {finding.title}" for _, finding, _ in items[:6])
            if len(items) > 6:
                body += f"\n(+{len(items) - 6} more)"
            click = items[0][1].click
        if dry:
            print(f"[dry-run] PUSH {severity:6} {cls:18} {title}\n{body}\n  -> {click or '-'}\n")
            continue
        try:
            publish_ntfy(cfg, cfg["ntfy"]["topics"]["alerts"], title, body,
                         PRIORITY.get(severity, PRIORITY["medium"]),
                         [CLASS_TAGS.get(cls, "bell")], click)
        except (urllib.error.URLError, OSError) as error:
            print(f"ntfy publish failed: {error}", file=sys.stderr)
            continue
        for _, finding, _ in items:
            conn.execute(
                "UPDATE incidents SET notified_at = ?, notify_count = notify_count + 1 WHERE key = ?",
                (stamp, finding.key),
            )
            log_event(conn, "alert", f"{cls}: {finding.title}")
        if verbose:
            print(f"pushed {cls}: {title}")

    own = cycle.namespaces
    for row in conn.execute("SELECT * FROM incidents WHERE resolved_at IS NULL").fetchall():
        if row["namespace"] not in own or row["key"] in cycle.findings:
            continue
        absent = (row["absent_streak"] or 0) + 1
        if stamp - (row["last_seen"] or stamp) < clear_seconds:
            conn.execute("UPDATE incidents SET absent_streak = ? WHERE key = ?", (absent, row["key"]))
            continue
        conn.execute("UPDATE incidents SET absent_streak = ?, resolved_at = ? WHERE key = ?",
                     (absent, stamp, row["key"]))
        log_event(conn, "cleared", f"{row['cls']}: {row['title']}")
        if verbose:
            print(f"cleared {row['cls']}: {row['title']}")
        if dry:
            print(f"[dry-run] CLEARED {row['cls']}: {row['title']}")

    conn.execute("DELETE FROM incidents WHERE resolved_at IS NOT NULL AND last_seen < ?",
                 (stamp - 30 * 86400,))


# ------------------------------------------------------------------- commands


def build_clients(cfg):
    arrs = {}
    for name in ("radarr", "sonarr"):
        if name in cfg:
            arrs[name] = Arr(name, cfg[name])
    prowlarr = Prowlarr("prowlarr", cfg["prowlarr"]) if "prowlarr" in cfg else None
    seerr = Seerr(cfg["seerr"]) if "seerr" in cfg else None
    qbt = Qbt(cfg["qbittorrent"])
    return arrs, prowlarr, seerr, qbt


def mark_dispatch(conn):
    """Record that a cycle reached its decision point.

    `last_cycle` only says the process ran; a cycle that hangs on a dead NAS and
    gets killed for it stops here, which is what separates "the NAS is off"
    from "the watchdog is wedged".
    """
    kv_set(conn, "last_dispatch", now())


def cmd_cycle(cfg, conn, dry: bool, verbose: bool):
    try:
        return run_cycle(cfg, conn, dry, verbose)
    finally:
        # Outside run_cycle on purpose: a cycle killed mid-flight still ran, and
        # the tripwire has to be able to tell that apart from "never started".
        kv_set(conn, "last_cycle", now())
        conn.commit()


def run_cycle(cfg, conn, dry: bool, verbose: bool):
    until = snooze_until(cfg)
    if until > now():
        # Off duty on purpose: no polling, no incidents. The heartbeat is still
        # stamped, otherwise the tripwire would call the pause a failure.
        if verbose:
            print(f"snoozed until {clock(until)}")
        mark_dispatch(conn)
        conn.commit()
        return 0

    cycle = Cycle(cfg, conn)
    snap = Snapshot()
    try:
        arrs, prowlarr, seerr, qbt = build_clients(cfg)
    except FetchError as error:
        cycle.add(Finding(key="self:config", namespace="self:", cls="self-config", severity="urgent",
                          title="Watchdog is misconfigured", body=str(error)))
        dispatch(cfg, conn, cycle, dry, verbose)
        mark_dispatch(conn)
        conn.commit()
        return 1

    probes = {name: (lambda a=arr: a.get("system/status")) for name, arr in arrs.items()}
    if prowlarr:
        probes["prowlarr"] = lambda: prowlarr.get("system/status")
    if seerr:
        probes["seerr"] = lambda: seerr.get("status")
    check_reachability(cycle, cfg, probes)

    try:
        collect(snap, cfg, arrs, prowlarr, seerr, qbt)
    except FetchError as error:
        # Still dispatch what the reachability probes found, otherwise a dead
        # NAS would only ever page on the second cycle. The heartbeat is bumped
        # anyway: "the NAS is down" is not "the watchdog is dead".
        print(f"collect failed: {error}", file=sys.stderr)
        kv_set(conn, "last_error", str(error))
        dispatch(cfg, conn, cycle, dry, verbose)
        mark_dispatch(conn)
        conn.commit()
        return 0

    # Requests run before health so that "someone is waiting on this" is known
    # when indexer trouble is classified.
    check_disk(snap, cycle, cfg)
    check_queue(snap, cycle, cfg)
    if seerr is not None:
        check_requests(snap, cycle, cfg, seerr)
        check_issues(cycle, cfg, seerr)
    check_health(snap, cycle)
    check_watches(snap, cycle, cfg, qbt)
    register_watches(snap, cycle, cfg)
    dispatch(cfg, conn, cycle, dry, verbose)
    kv_set(conn, "last_ok", now())
    mark_dispatch(conn)
    kv_set(conn, "last_error", "")
    counted = {row["kind"]: row["n"] for row in conn.execute(
        "SELECT kind, COUNT(*) AS n FROM events WHERE ts > ? GROUP BY kind", (now() - 86400,))}
    if verbose:
        print(f"cycle ok: {len(cycle.findings)} finding(s), blocked={cycle.blocked}, watches "
              f"{conn.execute('SELECT COUNT(*) AS n FROM watches WHERE archived = 0').fetchone()['n']}, "
              f"events 24h {counted}")
    conn.commit()
    return 0


def cmd_digest(cfg, conn, dry: bool, verbose: bool):
    """The home for everything that is true but does not deserve a push."""
    if snoozed(cfg):
        # A digest about a stack that is deliberately off is pure noise; the
        # window simply stays open, so the first digest after the pause covers
        # the whole gap.
        return 0
    since = float(kv_get(conn, "last_digest", "0") or 0) or (now() - 86400)
    window = max(1, round((now() - since) / 3600))
    counts = {row["kind"]: row["n"] for row in conn.execute(
        "SELECT kind, COUNT(*) AS n FROM events WHERE ts > ? GROUP BY kind", (since,))}
    incidents = conn.execute(
        "SELECT * FROM incidents WHERE last_seen > ? AND route != 'quiet'"
        " ORDER BY cls, last_seen DESC", (since,)).fetchall()
    indexers = [row for row in incidents if row["cls"].startswith("indexer-")]
    others = [row for row in incidents if not row["cls"].startswith("indexer-")]
    open_now = conn.execute("SELECT cls, title FROM incidents WHERE resolved_at IS NULL").fetchall()
    watches = conn.execute("SELECT COUNT(*) AS n FROM watches WHERE archived = 0").fetchone()["n"]

    lines = [
        f"{window}h: {counts.get('grab', 0)} grabbed, {counts.get('import', 0)} imported, "
        f"{counts.get('alert', 0)} pushed, {watches} in flight, {len(open_now)} open."
    ]
    if indexers:
        lines.append("Indexers: " + ", ".join(
            f"{row['title'].split(': ', 1)[-1]} ×{row['flaps'] + 1} (last {clock(row['last_seen'])})"
            for row in indexers[:5]))
    if others:
        lines.append("Notices: " + "; ".join(row["title"] for row in others[:5]))
    try:
        waiting = json.loads(kv_get(conn, "waiting", "[]") or "[]")
    except ValueError:
        waiting = []
    if waiting:
        lines.append("Waiting: " + ", ".join(waiting[:3]))
    if open_now:
        lines.append("Still open: " + "; ".join(row["cls"] for row in open_now[:4]))
    if len(lines) == 1 and not incidents:
        lines.append("Nothing needed attention.")
    body = "\n".join(lines)
    if dry:
        print(f"[dry-run] DIGEST\n{body}\n")
        return 0
    publish_ntfy(cfg, cfg["ntfy"]["topics"]["log"], "Daily digest", body, PRIORITY["low"],
                 [CLASS_TAGS["digest"]], cfg["ntfy"]["public"])
    kv_set(conn, "last_digest", now())
    conn.commit()
    return 0


def cmd_tripwire(cfg, conn, dry: bool, verbose: bool):
    """Page when no cycle reaches its checks, once, then on the renotify schedule.

    This check cannot rely on the incident table (the thing that writes it may be
    dead), but it must not become a machine gun either: a wedged watchdog used
    to publish every 5 minutes forever.
    """
    if snoozed(cfg):
        return 0
    stamp = now()
    stale = cfg["thresholds"]["stale_cycle_minutes"] * 60
    last = float(kv_get(conn, "last_cycle", "0") or 0)
    last_dispatch = float(kv_get(conn, "last_dispatch", "0") or 0)
    last_ok = float(kv_get(conn, "last_ok", "0") or 0)
    error = (kv_get(conn, "last_error", "") or "").strip()
    running = last and stamp - last < stale
    deciding = last_dispatch and stamp - last_dispatch < stale
    if running and deciding:
        kv_set(conn, "tripwire_since", 0)
        kv_set(conn, "tripwire_notified_at", 0)
        kv_set(conn, "tripwire_notify_count", 0)
        conn.commit()
        return 0
    if not last:
        body = "The watchdog has never completed a cycle."
    elif not running:
        body = f"The watchdog has not completed a cycle for {human_age(stamp - last)}."
    elif not last_dispatch:
        body = "The watchdog runs but has never reached its checks."
    else:
        # Alive and polling, but every cycle dies before deciding anything: a
        # NAS outage is not a dead unit, so name the actual symptom.
        body = (f"The watchdog runs but no cycle has reached its checks for "
                f"{human_age(stamp - last_dispatch)}."
                + (f" Last full poll: {human_age(stamp - last_ok)} ago." if last_ok else "")
                + (f" Last error: {error}" if error else ""))
    body += "\nCheck: systemctl status media-watchdog.service; journalctl -u media-watchdog"
    if dry:
        print(f"[dry-run] TRIPWIRE: {body}")
        return 0

    since = float(kv_get(conn, "tripwire_since", "0") or 0)
    notified = float(kv_get(conn, "tripwire_notified_at", "0") or 0)
    count = int(kv_get(conn, "tripwire_notify_count", "0") or 0)
    schedule = ((cfg.get("notify") or {}).get("renotify_hours") or {}).get("page") or []
    if notified:
        step = count - 1
        if not (0 <= step < len(schedule)) or stamp - notified < schedule[step] * 3600:
            if verbose:
                print(f"tripwire already paged {human_age(stamp - notified)} ago, holding")
            return 0
    if not since:
        since = stamp
    kv_set(conn, "tripwire_since", since)
    try:
        publish_ntfy(cfg, cfg["ntfy"]["topics"]["alerts"], "Watchdog is not running", body,
                     PRIORITY["urgent"], [CLASS_TAGS["self-stale"]], None)
    except (urllib.error.URLError, OSError) as error:
        # Nothing was delivered, so nothing may be counted as delivered.
        print(f"ntfy publish failed: {error}", file=sys.stderr)
        conn.commit()
        return 1
    kv_set(conn, "tripwire_notified_at", stamp)
    kv_set(conn, "tripwire_notify_count", count + 1)
    log_event(conn, "alert", f"self-stale: {body.splitlines()[0]}")
    conn.commit()
    return 0


def cmd_selftest(cfg, conn, dry: bool, verbose: bool):
    arrs, prowlarr, seerr, qbt = build_clients(cfg)
    lines = []
    lines.append(f"qBittorrent: {len(qbt.torrents())} torrent(s)")
    for name, arr in arrs.items():
        status = arr.get("system/status")
        lines.append(f"{name}: v{status.get('version')} health={len(arr.get('health'))}")
    if prowlarr:
        lines.append(f"prowlarr: health={len(prowlarr.get('health'))}")
    if seerr:
        status = seerr.get("status")
        lines.append(f"seerr: v{status.get('version')}")
    body = "\n".join(lines)
    if dry:
        print(f"[dry-run] SELFTEST\n{body}")
        return 0
    publish_ntfy(cfg, cfg["ntfy"]["topics"]["log"], "Watchdog online", body, PRIORITY["low"],
                 ["white_check_mark"], cfg["ntfy"]["public"])
    print(body)
    return 0


def handle_term(signum, _frame):
    # systemd escalates to SIGTERM when a cycle overruns TimeoutStartSec. Raising
    # SystemExit instead of dying on the spot keeps the unwinding path alive, so
    # the heartbeat is still recorded and a hang is not mistaken for a dead unit.
    raise SystemExit(128 + signum)


def main(argv=None):
    global REQUEST_TIMEOUT
    parser = argparse.ArgumentParser(description="family media stack watchdog")
    parser.add_argument("--config", default=os.environ.get("MEDIA_WATCHDOG_CONFIG", "/etc/media-watchdog/config.json"))
    parser.add_argument("--db", default=os.environ.get("MEDIA_WATCHDOG_DB", "/var/lib/media-watchdog/state.db"))
    parser.add_argument("--dry-run", action="store_true", help="print decisions, never publish or call the agent")
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("command", choices=["cycle", "digest", "tripwire", "selftest"])
    args = parser.parse_args(argv)

    with open(args.config) as handle:
        cfg = json.load(handle)
    REQUEST_TIMEOUT = float((cfg.get("thresholds") or {}).get("request_timeout_s") or REQUEST_TIMEOUT)
    signal.signal(signal.SIGTERM, handle_term)
    conn = open_db(args.db)
    handler = {"cycle": cmd_cycle, "digest": cmd_digest, "tripwire": cmd_tripwire, "selftest": cmd_selftest}[args.command]
    return handler(cfg, conn, args.dry_run, args.verbose)


if __name__ == "__main__":
    sys.exit(main())

# Host-local on purpose: everything it watches lives off-flake (the family
# Sonarr/Radarr/Prowlarr/Seerr are SynoCommunity packages on the NAS), and the
# topology below is the same tailnet-only one encoded in downloads-export.nix.
#
# The watchdog decides everything with plain HTTP polling; the LLM only rewords
# a finding that the deterministic checks already made, with a template
# fallback, so an API outage never silences an alert. It is opt-in per class
# (`policy.<class>.agent`) and never used for the digest.
#
# Findings carry two independent axes: the *route* (phone / daily digest /
# recorded only) and the severity (how loud the phone message is). Only
# page-route incidents push, only once they have survived their confirmation
# window, and only a total indexer outage that blocks a request or a download
# is allowed onto that route. Everything else — one flaky public tracker, an
# arr asking to be updated — is the digest's business.
{ config, lib, pkgs, ... }:

let
  nas = "100.86.179.75";
  watchdog = pkgs.callPackage ../../packages/media-watchdog { };

  envSecret = config.age.secrets."hosts/genome/media-watchdog.env.age".path;
  agentKeySecret = config.age.secrets."modules/secrets/env/api-keys/zai.age".path;

  settings = {
    ntfy = {
      # Publish over loopback: no TLS, no DNS, no dependency on the tailnet
      # name resolving when something is on fire.
      publish = "http://127.0.0.1:2586";
      public = "https://${config.networking.hostName}.${config.my.tailscale.tailnetDomain}";
      topics = {
        alerts = "media-alerts";
        log = "media-log";
      };
    };

    qbittorrent = {
      url = "http://127.0.0.1:8081";
      # The arrs on the NAS are the family stack; the genome-hosted ones use
      # tv/movies and must never page.
      categories = [
        "fam-tv"
        "fam-movies"
      ];
    };

    radarr = {
      url = "http://${nas}:8310";
      web = "http://${nas}:8310";
      api_key_env = "RADARR_API_KEY";
    };
    sonarr = {
      url = "http://${nas}:8989";
      web = "http://${nas}:8989";
      api_key_env = "SONARR_API_KEY";
    };
    prowlarr = {
      url = "http://${nas}:9696";
      web = "http://${nas}:9696";
      api_key_env = "PROWLARR_API_KEY";
    };
    seerr = {
      url = "http://${nas}:5055";
      web = "http://${nas}:5055";
      api_key_env = "SEERR_API_KEY";
    };

    downloads_dir = "/media/downloads";
    thresholds = {
      check_delay_s = 300; # the "+5 min after grab" recheck
      stall_minutes = 30;
      import_pending_minutes = 10;
      pending_approval_hours = 2;
      stalled_pipeline_hours = 12; # released + monitored + no file = page
      not_in_arr_minutes = 60;
      disk_warn_gib = 100;
      disk_urgent_gib = 20;
      arr_unreachable_after = 3;
      # One HTTP request (retried once) to an off NAS must not eat the cycle:
      # probes run in parallel and dispatch has to land inside TimeoutStartSec.
      request_timeout_s = 10;
      clear_minutes = 15; # absence needed before an incident is closed
      stale_cycle_minutes = 10;
    };

    # The one thing nothing in the stack can report: the NAS is off on purpose.
    # Until this local timestamp the watcher does not poll, does not page and
    # does not digest, then resumes on its own. Empty = always on duty. One-shot
    # by design, so delete the value once it has passed.
    # snooze_until = "2026-11-22T12:00";

    # Two independent axes: route says *where* a finding goes, severity says how
    # loud it is when it does reach the phone. Route is policy, not urgency, so
    # a class can be muted without touching the checks.
    policy = {
      # A single flaky public indexer is not news. Only a total outage that is
      # actually blocking a download or a request pages, once, after 45 min.
      "indexer-down" = {
        route = "digest";
      };
      "indexer-all-down" = {
        route = "page";
        severity = "high";
        confirm_minutes = 45;
      };
      "health-other" = {
        route = "digest";
        severity = "low";
      };
      "import-blocked" = {
        route = "page";
        severity = "high";
        confirm_minutes = 10;
        agent = true;
      };
      paused = {
        route = "digest";
      };
      "request-stalled" = {
        route = "page";
        severity = "high";
        agent = true;
      };
    };

    notify = {
      # Nothing that clears on its own is worth a push; the digest records it.
      resolved = "digest";
      # Renotify schedule for page-route incidents only, then stop until it
      # clears. Digest-route incidents are never re-pushed.
      renotify_hours.page = [
        6
        12
        24
      ];
    };

    agent = {
      enable = true;
      model = "zai/glm-5.3-flash";
      timeout = 60;
      # Opt-in per class through `policy.<class>.agent`; the digest is always
      # template-only. This is the ceiling, not the expected usage.
      daily_budget = 3;
    };
  };

  configFile = pkgs.writeText "media-watchdog.json" (builtins.toJSON settings);

  # Secrets are handed over as systemd credentials (root reads them before
  # dropping privileges), so the service user never needs read access to
  # /run/agenix and the keys never land in /run or in the unit file.
  run = pkgs.writeShellScript "media-watchdog-run" ''
    set -euo pipefail
    set -a
    . "$CREDENTIALS_DIRECTORY/arr-env"
    set +a
    export ZAI_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/zai")"
    exec ${watchdog}/bin/media-watchdog "$@"
  '';

  common = {
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "tailscaled.service"
      "qbittorrent.service"
      "ntfy-sh.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      User = "media-watchdog";
      Group = "media-watchdog";
      StateDirectory = "media-watchdog";
      StateDirectoryMode = "0700";
      LoadCredential = [
        "arr-env:${envSecret}"
        "zai:${agentKeySecret}"
      ];
      Environment = [
        "MEDIA_WATCHDOG_CONFIG=${configFile}"
        "MEDIA_WATCHDOG_DB=/var/lib/media-watchdog/state.db"
        "HOME=/var/lib/media-watchdog"
        "PI_SKIP_VERSION_CHECK=1"
      ];
      TimeoutStartSec = "180s";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "full";
      ProtectHome = true;
      ProtectClock = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      PrivateDevices = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
        "AF_UNIX"
      ];
    };
  };
in
{
  users.groups.media-watchdog = { };
  users.users.media-watchdog = {
    isSystemUser = true;
    group = "media-watchdog";
    # statvfs on the download dir and, later, reading files it points alerts at.
    extraGroups = [ "media" ];
  };

  age.secrets."hosts/genome/media-watchdog.env.age" = {
    owner = "media-watchdog";
    group = "media-watchdog";
    mode = "0400";
  };

  my.secrets.requested = lib.mkIf config.my.secrets.enabled [
    "modules/secrets/env/api-keys/zai.age"
  ];

  systemd.services.media-watchdog = common // {
    description = "Family media stack watchdog (one poll cycle)";
    serviceConfig = common.serviceConfig // {
      ExecStart = "${run} cycle --verbose";
    };
  };

  systemd.timers.media-watchdog = {
    description = "Poll the family media stack every minute";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "3min";
      OnUnitActiveSec = "1min";
      AccuracySec = "10s";
      Unit = "media-watchdog.service";
    };
  };

  systemd.services.media-watchdog-digest = common // {
    description = "Family media stack daily digest";
    serviceConfig = common.serviceConfig // {
      ExecStart = "${run} digest --verbose";
    };
  };

  systemd.timers.media-watchdog-digest = {
    description = "Daily media stack digest";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 09:00:00";
      RandomizedDelaySec = "3min";
      Persistent = true;
      Unit = "media-watchdog-digest.service";
    };
  };

  # No local check can report "the checker is dead", so a second, trivial unit
  # asserts that cycles still reach their checks; it pages once and then only on
  # the renotify schedule, and stays quiet while the watcher is snoozed.
  systemd.services.media-watchdog-tripwire = common // {
    description = "Alert when the media watchdog stops completing cycles";
    serviceConfig = common.serviceConfig // {
      ExecStart = "${run} tripwire --verbose";
    };
  };

  # Not scheduled: `systemctl start media-watchdog-selftest` on demand.
  systemd.services.media-watchdog-selftest = common // {
    description = "Media watchdog connectivity check (posts to media-log)";
    serviceConfig = common.serviceConfig // {
      ExecStart = "${run} selftest --verbose";
    };
  };

  systemd.timers.media-watchdog-tripwire = {
    description = "Check the media watchdog is still alive";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "15min";
      OnUnitActiveSec = "5min";
      Unit = "media-watchdog-tripwire.service";
    };
  };
}

# Host-local on purpose: the export encodes the tailnet-only topology of the
# family media stack (NAS is buxtorf-synology, not managed by the flake).
#
# Read-only NFS export of the download dir so the family arrs on the Synology
# can import (copy) completed torrents. With the Mullvad exit node active,
# genome's LAN-IP traffic is dropped, so genome <-> NAS traffic must use
# tailnet addresses; binding nfsd to the tailscale IP keeps the export
# tailnet-only (defense in depth on top of the client restriction below).
#
# NFSv3, not v4: DSM's kernel NFS client cannot complete an NFSv4 mount
# (its mount.nfs predates minor versions and fails with EPROTONOSUPPORT),
# so v3 is the newest protocol the NAS can actually speak.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  nasTailnetIp = "100.86.179.75";
  tailnetIp = config.my.tailscale.self.ip;

  # nfsd binds to the tailscale address alone (hostName below), so it must not
  # start before that address exists. At boot nfs-server used to race tailscaled
  # and die with errno 99 ("Cannot assign requested address"), which kept the
  # export dead until some later rebuild happened to restart it (measured: the
  # address shows up ~2 min after tailscaled starts, so ordering alone is not
  # enough).
  waitForTailnetIp = pkgs.writeShellScript "nfs-wait-tailscale-ip" ''
    for _ in $(${pkgs.coreutils}/bin/seq 1 150); do
      if ${pkgs.iproute2}/bin/ip -4 -o addr show tailscale0 2>/dev/null \
        | ${pkgs.gnugrep}/bin/grep -qF '${tailnetIp}/32'; then
        exit 0
      fi
      ${pkgs.coreutils}/bin/sleep 2
    done
    echo "nfs: ${tailnetIp} never appeared on tailscale0" >&2
    exit 1
  '';
in
{
  services.nfs = {
    settings = {
      nfsd = {
        vers2 = false;
        vers3 = true;
      };
      # Pin mountd's port so the tailnet exposure is a fixed, known set.
      mountd.port = 20048;
    };

    server = {
      enable = true;
      hostName = tailnetIp;

      # Read-only: the NAS only ever reads. Default root_squash maps the NAS
      # root to nobody, which can still read everything because qBittorrent's
      # UMask 0002 leaves files 664 and dirs 2775 (world-readable).
      exports = {
        "/media/downloads" = {
          "${nasTailnetIp}" = [
            "ro"
            "async"
            "no_subtree_check"
          ];
        };
      };
    };
  };

  systemd.services.nfs-server = {
    wants = [ "tailscaled.service" ];
    after = [ "tailscaled.service" ];
    serviceConfig = {
      TimeoutStartSec = "10min";
      ExecStartPre = lib.mkAfter [ "${waitForTailnetIp}" ];
    };
  };

  # v3 needs rpcbind (111) and mountd (20048) in addition to 2049. Those are
  # already reachable from the tailnet (the tailscale interface chain accepts
  # all traffic) and stay blocked from the LAN by nixos-fw; the export above
  # remains restricted to the NAS's IP.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    2049
    111
    20048
  ];
}

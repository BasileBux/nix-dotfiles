# Self-hosted ntfy: the alerting transport (media-watchdog publishes here).
#
# No auth on purpose: the listener is bound to loopback and only reachable
# through tailscale serve, the same trust model as qBittorrent's WebUI. Anyone
# in the tailnet can publish and subscribe.
#
# Exposed on the node's own MagicDNS name (my.tailscale.serveRoot), not as a
# Tailscale Service: the tailnet already sits at the 10-Service soft limit, and
# an 11th Service is advertised with a TailVIP but never becomes approveable.
#
# upstream-base-url is NOT a privacy leak: a self-hosted server cannot talk to
# APNs, so it asks the public ntfy.sh to emit a silent "poll request" that
# wakes the iOS app; only a message id and a hash of the subscription URL go
# upstream, the app then fetches the real content from this server. Without it
# iOS delivery is delayed by up to hours (app background refresh).
{ self, ... }:
{
  flake.module.ntfy = {
    imports = [ self.flakeModules.services ];
    nixos =
      { config, lib, ... }:
      let
        cfg = config.my.services.ntfy;
        nodeUrl = "https://${config.networking.hostName}.${config.my.tailscale.tailnetDomain}";
      in
      {
        options.my.services.ntfy = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether to enable the ntfy push notification server (served on the tailnet).";
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 2586;
            description = "Loopback port for the ntfy HTTP listener.";
          };

          baseUrl = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              URL clients use to reach this server. Defaults to the node's
              tailnet URL. The iOS app's "default server" must match it exactly
              (no trailing slash), or iOS push polls the wrong host.
            '';
          };

          upstreamBaseUrl = lib.mkOption {
            type = lib.types.str;
            default = "https://ntfy.sh";
            description = ''
              Firebase/APNs-connected server used to deliver push requests for
              iOS clients. Set to "" to disable (delivery then degrades to
              background polling) or to a private APNs-enabled server.
            '';
          };
        };

        config = lib.mkIf cfg.enable {
          services.ntfy-sh = {
            enable = true;
            settings = {
              base-url = if cfg.baseUrl != null then cfg.baseUrl else nodeUrl;
              listen-http = "127.0.0.1:${toString cfg.port}";
              behind-proxy = true;
              log-level = "info";
            }
            // lib.optionalAttrs (cfg.upstreamBaseUrl != "") {
              upstream-base-url = cfg.upstreamBaseUrl;
            };
          };

          my.services.ports.ntfy = cfg.port;
          my.tailscale.serveRoot = lib.mkIf config.services.tailscale.enable cfg.port;
        };
      };
  };
}

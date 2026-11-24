# Options tier is always imported (via flake.module.default) so service
# modules can always reference my.tailscale.*; the tailscale module is the
# opt-in. Serving uses the CLI instead of the declarative
# services.tailscale.serve because set-config cannot express TLS termination
# on 443 with a plain-HTTP upstream (tailscale#18381, #19724, nixpkgs#530174).
{ self, ... }:
{
  flake.module.tailscale-options = {
    nixos =
      { config, lib, ... }:
      {
        options.my.tailscale = {
          tailnetDomain = lib.mkOption {
            type = lib.types.str;
            default = self.tailnet.domain;
            description = ''
              MagicDNS domain of the tailnet, injected by mkHost. Used to
              derive public service URLs (https://<name>.<tailnetDomain>).
            '';
          };

          self = lib.mkOption {
            type =
              with lib.types;
              nullOr (submodule {
                options.ip = lib.mkOption {
                  type = nullOr str;
                  default = null;
                  description = ''
                    This host's static tailscale IP, from
                    flake.machines.<hostname>.tailscale.ip. Only for consumers
                    that structurally need an IP (bind addresses, from=
                    restrictions); prefer MagicDNS names otherwise.
                  '';
                };
              });
            default = self.machines.${config.networking.hostName}.tailscale or null;
            description = "This machine's entry from the machines registry, or null.";
          };

          routes = lib.mkOption {
            type = with lib.types; listOf str;
            default = [ ];
            example = [ "192.168.122.0/24" ];
            description = ''
              Subnets to advertise as routes (tailscale set
              --advertise-routes). Inert unless the tailscale module is
              enabled. Routes still need tailnet-side approval unless
              autoApprovers covers them.
            '';
          };

          serve = lib.mkOption {
            type =
              with lib.types;
              attrsOf (submodule {
                options.port = lib.mkOption {
                  type = port;
                  description = ''
                    Local port the service listens on. The service must bind
                    127.0.0.1 (or all loopback); tailscale terminates TLS and
                    proxies to it.
                  '';
                };
              });
            default = { };
            description = ''
              Services to expose on the tailnet: attribute name = service name
              (reachable at https://<name>.<tailnetDomain>), port = local
              loopback port. Inert unless the tailscale module is enabled.
            '';
          };

          serveRoot = lib.mkOption {
            type = lib.types.nullOr lib.types.port;
            default = null;
            description = ''
              Local loopback port to proxy at the root of this node's own
              MagicDNS name (https://<hostname>.<tailnetDomain>).

              Unlike my.tailscale.serve this creates no Tailscale Service: it
              needs no admin approval and consumes no Service slot. The tailnet
              is soft-limited to 10 active Services, and an 11th is advertised
              with a TailVIP but never becomes approveable (no "Service hosts"
              entry appears in the admin console).
            '';
          };
        };
      };
  };

  flake.module.tailscale = {
    imports = [ self.flakeModules.tailscale-options ];
    nixos =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        tailscale = lib.getExe config.services.tailscale.package;
        # tailscaled is active long before it holds a netmap; `serve` and
        # `set` fail with "netMap is nil" during that window.
        waitForRunning = ''
          running() {
            ${tailscale} status --json | ${lib.getExe pkgs.jq} -e '.BackendState == "Running"' >/dev/null
          }
          for _ in $(seq 1 120); do
            running && break
            sleep 1
          done
          running || { echo "tailscaled backend never reached Running" >&2; exit 1; }
        '';
      in
      {
        config = lib.mkMerge [
          {
            services.tailscale.enable = true;
            services.tailscale.useRoutingFeatures = lib.mkDefault "client";
            services.tailscale.openFirewall = lib.mkDefault true;
          }

          {
            systemd.services.tailscale-routes = {
              description = "Advertise subnet routes through tailscale";
              after = [
                "network-online.target"
                "tailscaled.service"
                "tailscaled-set.service"
              ];
              wants = [ "network-online.target" ];
              wantedBy = [ "multi-user.target" ];

              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                Restart = "on-failure";
                RestartSec = 5;
                ExecStop = "${tailscale} set --advertise-routes=";
                ExecStart = pkgs.writeShellScript "tailscale-routes" ''
                  set -euo pipefail
                  ${waitForRunning}
                  ${tailscale} set --advertise-routes=${lib.escapeShellArg (lib.concatStringsSep "," config.my.tailscale.routes)}
                '';
              };
            };
          }

          {
            systemd.services.tailscale-serve = {
              description = "Advertise registered services through tailscale serve";
              after = [
                "network-online.target"
                "tailscaled.service"
                "tailscaled-set.service"
              ];
              wants = [ "network-online.target" ];
              wantedBy = [ "multi-user.target" ];

              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                Restart = "on-failure";
                RestartSec = 5;
                ExecStop = "${tailscale} serve reset";
                ExecStart = pkgs.writeShellScript "tailscale-serve" (
                  lib.concatStringsSep "\n" (
                    [
                      ''
                        set -euo pipefail
                        ${waitForRunning}
                        # CLI refuses to flip a port's serve type in place,
                        # so start clean to keep the apply declarative.
                        ${tailscale} serve reset >/dev/null
                      ''
                    ]
                    ++ lib.mapAttrsToList (
                      name: serve:
                      "${tailscale} serve --bg --service=svc:${name} --https=443 http://127.0.0.1:${toString serve.port}"
                    ) config.my.tailscale.serve
                    ++ lib.optional (config.my.tailscale.serveRoot != null) (
                      "${tailscale} serve --bg --https=443 http://127.0.0.1:${toString config.my.tailscale.serveRoot}"
                    )
                  )
                );
              };
            };
          }
        ];
      };
  };
}

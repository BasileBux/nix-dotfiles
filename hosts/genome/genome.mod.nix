{ lib, inputs, ... }:
{
  flake.nixosConfigurations.genome =
    (import ../../lib/mkHost.nix {
      inherit inputs lib;
      nixosSystem = inputs.nixos-raspberrypi.lib.nixosSystem;
    })
      {

        name = "genome";
        stateVersion = "26.05";
        system = "aarch64-linux";

        modules = with inputs.self.flakeModules; [
          personal
          slop
          ssh-server
          tmux
          tailscale
          vaultwarden
          linkwarden
          ntfy
          jellyfin
          upsnap
          syncthing
        ];

        nixosModules = [
          ./extra-config.nix
          ./services.nix
          ./qbittorrent.nix
          ./downloads-export.nix
          ./media-watchdog.nix
          {
            my.nushell.accentColor = "#fb1e2e";
            my.ssh.enableFail2ban = false;

            my.ssh.extraAuthorizedKeys = [
              # ipad / iphone through tailscale (termius), or from home LAN (v4/v6)
              "from=\"100.122.103.5,100.84.142.57,192.168.1.0/24,2a02:1210:7622:fb00::/64\"  ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIG3JtMPAdhCamdxtzssUutjNaCyGtsUVltvtLakwuPze"
              # upsnap on genome (raspberry pi) through tailscale and eth0 LAN
              "from=\"192.168.1.191,100.82.254.103\"  ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUZ/0p/7j6gcvZS1Cm8f2PP2dzrNN5WSxvMJQaPLzFv upsnap@raspberrypi"
            ];

            # Orgfiles: syncthing hub for the tailnet; hourly jj snapshots.
            # Mesh topology lives in fleet.nix, device IDs in hosts/*/identity.nix.
            my.syncthing.snapshot.repos = [ "orgfiles" ];
          }
          inputs.nixos-raspberrypi.nixosModules.raspberry-pi-5.base
        ];
      };
}

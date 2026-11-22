{
  flake.module.nix.nixos = { pkgs, config, ... }: {
    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
        "cgroups"
        "pipe-operators"
      ];
      use-cgroups = true;
      use-xdg-base-directories = true;
      warn-dirty = false;
      # Remote deployments (`nh --target-host ... --store ssh-ng://...`) send the
      # client settings to the target's nix-daemon; untrusted users get them dropped.
      trusted-users = [ config.my.settings.username ];
    };
    nixpkgs.config.allowUnfree = true;
    nix.channel.enable = false;
    nix.package = pkgs.nixVersions.latest;
    nix.optimise.automatic = true;
    programs.nh = {
      enable = true;
      clean = {
        enable = true;
        extraArgs = "--keep-since 2w --keep 10 --optimise";
        dates = "daily";
      };
      flake = ".#${config.my.settings.hostname}";
    };
    # `nh` diffs closures with dix, including on the --target-host side (>= 3.0.0).
    environment.systemPackages = [ pkgs.dix ];
  };
}

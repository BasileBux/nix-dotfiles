{
  config,
  pkgs,
  ...
}:
{
  boot = {
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = false;
    };
    kernelPackages = pkgs.linuxPackages_latest;
    supportedFilesystems = [ "ntfs" ];
  };

  networking = {
    interfaces.enp3s0.wakeOnLan.enable = true;
    firewall = {
      allowedUDPPorts = [ 9 ];
      allowPing = true;
    };
  };

  # Used for upsnap WOL + remote shutdown
  security.sudo.extraRules = [
    {
      users = [ config.my.settings.username ];
      commands = [
        {
          command = "/run/current-system/sw/bin/poweroff";
          options = [ "NOPASSWD" ];
        }
        {
          command = "/run/current-system/sw/bin/reboot";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  services.power-profiles-daemon.enable = true;

  # Android debugging over USB (adb).
  # systemd >= 258 tags ADB devices with uaccess, but that only grants ACLs
  # to local seat sessions — over SSH you still get "no permissions", so
  # grant the adbusers group rw on Samsung USB devices instead.
  # Samsung vendor id is 04e8 (nix-shell -p usbutils --run "lsusb")
  services.udev.extraRules = ''
    SUBSYSTEM=="usb", ATTR{idVendor}=="04e8", MODE="0660", GROUP="adbusers", TAG+="uaccess"
  '';
  users.groups.adbusers = { };
  users.users.${config.my.settings.username}.extraGroups = [ "adbusers" ];
  environment.systemPackages = [ pkgs.android-tools ];
}

# Summary: Minimal SD image configuration for cmrpi1; deploy with deploy-rs after boot.
{
  pkgs,
  lib,
  stateVersion,
  hostname,
  username,
  ...
}:
{
  imports = [
    ../../base-nixos.nix
    ../common/default.nix
    ../../../modules/hardware/RaspberryPi4
    ../common/boot.nix
    ./disks.nix
    ./network.nix
    ../../../modules/sdImage/custom.nix
  ];

  system.stateVersion = stateVersion;
  networking.hostName = hostname;

  # Disable only device tree overlays to avoid the Python libfdt issue in the builder
  hardware.deviceTree.overlays = lib.mkForce [ ];

  # Allow missing kernel modules during SD image build (the default SD image config
  # includes modules that are not in the RPi kernel)
  boot.initrd.allowMissingModules = true;

  # Basic user configuration
  users.users.${username} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
    ];
    shell = lib.mkDefault pkgs.bash;
  };

  # Enable sudo for wheel group
  security.sudo.wheelNeedsPassword = lib.mkForce false;

  # Bootloader configuration for Raspberry Pi 4
  boot.loader.generic-extlinux-compatible.enable = lib.mkForce true;

  # Boot configuration handled by sd-image.nix and hardware modules
}
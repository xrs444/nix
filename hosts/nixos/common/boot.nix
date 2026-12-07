# Common boot configuration for NixOS hosts
{
  config,
  lib,
  pkgs,
  ...
}:
{
  # bootvine (NixOS 26.11+): live systemd job tree on tty12 during boot and
  # shutdown. Starts in the systemd initrd, hands the console back once the
  # display manager takes its VT or the default target is reached. Only the
  # x86_64 hosts import this file (xsvr1-4, xcomm1, xdt1-t, xlt2-s).
  services.bootvine.enable = lib.mkDefault true;

  boot = {
    loader = {
      systemd-boot = {
        enable = lib.mkDefault true;
        configurationLimit = lib.mkDefault 5;
      };
      efi.canTouchEfiVariables = lib.mkDefault true;
    };

  };
}

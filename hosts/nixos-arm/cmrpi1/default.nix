# Summary: NixOS ARM host configuration for cmrpi1 - Raspberry Pi 4 (4GB, SD) at the CMR site: AdGuard DNS + Alloy telemetry collector
#
# CMR site (192.168.0.0/24) is linked to home by an IPsec tunnel between the
# ER605 and the Firewalla (not through this host), so cmrpi1 is NOT a router or
# VPN endpoint: it resolves DNS for the site and pushes site telemetry home
# (modules/services/alloy-cmr). Tailscale is per-device access only
# (tailscale-access role: no routes in or out).
{
  hostname,
  lib,
  pkgs,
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
    ../../common
  ];

  networking.hostName = hostname;

  # Disable only device tree overlays to avoid the Python libfdt issue in the builder
  hardware.deviceTree.overlays = lib.mkForce [ ];

  # Bootloader configuration for Raspberry Pi 4 (U-Boot extlinux on the SD card)
  boot.loader.generic-extlinux-compatible.enable = lib.mkForce true;

  # Disable generic initrd modules not available in the RPi kernel
  boot.initrd.includeDefaultModules = false;
  boot.initrd.availableKernelModules = lib.mkForce [
    "usbhid"
    "usb-storage"
    "mmc_block"
    "ext4"
  ];

  # /boot (FIRMWARE) is a small FAT partition: keep the generation count low so an
  # atomic switch always has room (same reasoning as xpbx1).
  boot.loader.generic-extlinux-compatible.configurationLimit = 2;

  # Allow thomas-local to run switch-to-configuration without a password so a
  # failed bootloader/activation can be repaired over SSH (store paths change per
  # build, hence the glob).
  security.sudo.extraConfig = ''
    thomas-local ALL=(root) NOPASSWD: /nix/store/*/bin/switch-to-configuration *
  '';

  # BCM2835 hardware watchdog: reboots on a kernel lock-up (SD I/O hang). This is a
  # remote site with nobody to power-cycle the Pi.
  boot.kernelModules = [ "bcm2835_wdt" ];
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";
  systemd.settings.Manager.RebootWatchdogSec = "120s";

  # Keep /tmp in RAM to reduce SD card write cycles.
  boot.tmp.useTmpfs = true;

  # DNS for the site. Mirrors the live config captured from the Raspberry Pi OS
  # install (AdGuard Home in Docker, 2026-11-30): Quad9 DoH upstream, the
  # xrs444.net zone answered by xfw's resolver (reachable over the IPsec tunnel),
  # the tailnet zone by Tailscale's resolver, AdGuard DNS + AdAway filter lists,
  # no rewrites/rules/clients, DHCP off. The admin user is not declared here (a
  # bcrypt hash would land in the Nix store): set it in the web UI on first boot.
  services.adguardhome.settings = {
    dns = {
      upstream_dns = lib.mkForce [
        "https://dns10.quad9.net/dns-query"
        "[/corgi-squeaker.ts.net/]100.100.100.100"
        "[/xrs444.net/]172.18.10.250"
      ];
      bootstrap_dns = lib.mkForce [
        "9.9.9.10"
        "149.112.112.10"
        "2620:fe::10"
        "2620:fe::fe:10"
      ];
      upstream_mode = "load_balance";
      local_ptr_upstreams = [
        "100.100.100.100:53"
        "172.18.10.250:53"
      ];
      use_private_ptr_resolvers = true;
      cache_size = 4194304;
      ratelimit = 20;
      refuse_any = true;
    };
    querylog = {
      enabled = true;
      file_enabled = true;
      interval = "2160h";
    };
    filters = lib.mkForce [
      {
        enabled = true;
        url = "https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt";
        name = "AdGuard DNS filter";
        id = 1;
      }
      {
        enabled = true;
        url = "https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt";
        name = "AdAway Default Blocklist";
        id = 2;
      }
    ];
  };

  # Resolve through the local AdGuard, never via DHCP-supplied servers (the DHCP
  # server hands out this host as the primary DNS) or Tailscale's MagicDNS.
  networking.nameservers = [ "127.0.0.1" ];

  environment.systemPackages = with pkgs; [
    libraspberrypi
    raspberrypi-eeprom
    tmux
  ];

  nixpkgs.config.allowUnfree = true;

  # AdGuard Home's firewall rules (DNS 53, web UI 3000) live in modules/services/adguard,
  # scoped to the LAN / 172.16.0.0/12 / Tailscale ranges (N4). Do not re-open them
  # globally here: a blanket allowedTCPPorts entry would bypass that scoping.
}

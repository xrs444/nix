# Summary: Base NixOS configuration shared by x86_64 and ARM hosts, sets options and imports core modules.
# Base NixOS configuration shared between x86_64 and ARM platforms
{
  config,
  inputs,
  lib,
  pkgs,
  stateVersion ? "25.05",
  hostRoles ? [ ],
  generateManCache ? false,
  hostname ? null,
  username ? null,
  desktop ? null,
  platform ? null,
  enableHomeManager ? true,
  minimalImage ? false,
  ...
}:
{
  # Make hostRoles available to all imported modules
  _module.args = {
    inherit hostRoles;
  };

  imports = [
    inputs.home-manager.nixosModules.home-manager
    inputs.agenix.nixosModules.default
    inputs.sops-nix.nixosModules.sops
    inputs.disko.nixosModules.disko
    ../modules/users/default.nix
    ../modules/packages-nixos/default.nix
    ../modules/services/default.nix
    ../modules/security/hardening.nix
  ];

  # Integrated Home Manager: activates as part of `nixos-rebuild switch`, so it
  # rides the same push (CI deploy.yml) and pull (auto-upgrade role) paths the
  # system config already uses — no separate `home-manager switch` or timer
  # needed. inputs.home-manager.nixosModules.home-manager was imported above
  # but never configured (no `home-manager.users.*`), which is why it did
  # nothing until now. Skipped for minimal installer images (before deploy-rs
  # has run) and for hosts with enableHomeManager = false (servers with no
  # interactive user, e.g. xts1/xts2/cmrpi1/xpbx1/vocibuild).
  home-manager = lib.mkIf (enableHomeManager && !minimalImage && username != null) {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    sharedModules = [
      inputs.catppuccin.homeModules.catppuccin
      {
        catppuccin.autoEnable = lib.mkDefault false;
        catppuccin.enable = lib.mkDefault true;
      }
    ];
    extraSpecialArgs = {
      inherit inputs stateVersion desktop platform;
      hostName = hostname;
      inherit username;
    };
    users.${username} = ../homemanager;
  };

  time.timeZone = "America/Phoenix";
  console.keyMap = "us";
  services.udisks2.enable = true;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nix.settings.download-buffer-size = 134217728; # 128 MiB

  # Automated garbage collection (NixOS only)
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # Stale build directories. Builds killed or failed on a remote builder leave
  # their tree in /nix/var/nix/builds; on xsvr3 that reached 270 GB (2026-12-13)
  # and pushed / to 88% with only 37 GB in the store. Age rule: entries untouched
  # for 2 days are removed (a live build keeps touching its tree), the directory stays.
  systemd.tmpfiles.rules = [ "e /nix/var/nix/builds - - - 2d" ];

  # Collect unreferenced store paths from inside the daemon when free space gets
  # low, so a full build run cannot exhaust the disk between the weekly GC runs.
  # Hosts with small disks override these (xidm1).
  nix.settings.min-free = lib.mkDefault (10 * 1024 * 1024 * 1024); # 10 GiB
  nix.settings.max-free = lib.mkDefault (30 * 1024 * 1024 * 1024); # 30 GiB
  # Determinate Nix ignores nix.settings for daemon settings and reads only
  # /etc/nix/nix.custom.conf (see modules/services/remotebuilds), so the two
  # values above never reached the daemon (`nix show-config` showed min-free = 0
  # on 2026-12-14). Render them into that file; per-host overrides of
  # nix.settings.* still apply. The text merges with remotebuilds' lines.
  environment.etc."nix/nix.custom.conf".text = ''
    min-free = ${toString config.nix.settings.min-free}
    max-free = ${toString config.nix.settings.max-free}
  '';

  # Delete build logs (/nix/var/log/nix/drvs) older than 30 days via a
  # systemd-tmpfiles age rule (NixOS 26.11+; mtime-based, cleaned daily).
  # Works with the Determinate Nix package because its pname stays "nix".
  nix.buildLogRetention = lib.mkDefault "30d";

  # Automatically hard-link identical files in the store after each build
  nix.settings.auto-optimise-store = true;

  # Configure sops-nix to use the age key file
  sops.age.keyFile = "/etc/ssh/sops-age-key.txt";

  # Firefox on every host with a GUI (desktop != null), system-wide rather
  # than tied to a specific Home Manager user — so it's available regardless
  # of which user is logged in, not just the one HM-managed desktop user.
  environment.systemPackages = lib.optional (desktop != null) pkgs.firefox;

  system.stateVersion = stateVersion;
  nixpkgs.config.allowUnfree = true;

  documentation.man.cache.enable = generateManCache;
}

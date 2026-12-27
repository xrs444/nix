# Summary: Nix flake entrypoint for HomeProd, defines inputs, outputs, and configuration for NixOS and Darwin systems.
{
  nixConfig = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Increase download buffer to avoid warnings during flake evaluation
    download-buffer-size = 134217728; # 128 MiB (default is 64 MiB)
  };
  description = "nixos configuration";
  inputs = {
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    catppuccin.url = "github:catppuccin/nix";
    deploy-rs.url = "github:serokell/deploy-rs";
    # deploy-rs pins its own nixpkgs (2025-03-26), whose importCargoLock still
    # fetches crates from https://crates.io/api/v1/... — crates.io now 403s any
    # User-Agent starting with "curl/", which is exactly what nixpkgs' fetchurl
    # sends (confirmed live: "curl/8.7.1 Nixpkgs/26.05" -> 403). Our nixpkgs
    # (26.05) already routes crate fetches via static.crates.io instead
    # (pkgs/build-support/rust/import-cargo-lock.nix) — follow it here too so
    # deploy-rs's activate-rs build doesn't hit the dead endpoint (bug: CI run
    # 33146595655, all 4 aarch64 host deploys failed on this).
    deploy-rs.inputs.nixpkgs.follows = "nixpkgs";
    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/3";
    fh.url = "https://flakehub.com/f/DeterminateSystems/fh/0";
    home-manager.url = "github:nix-community/home-manager/release-26.11";
    # Use main branch which has fix for nix-dev path issue
    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    # Pinned only for xcog1's llama-server: Qwen4 support needs llama.cpp >= 1.1.1
    # (PR #33626), but the locked nixpkgs and nixpkgs-unstable both ship 1.0.0.
    # Drop this once nixpkgs-unstable's lock passes 1.1.1.
    nixpkgs-llama-cpp.url = "github:nixos/nixpkgs/a349d4b3ce421fa2a68b233bf13609665ebf0884";
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    nixos-hardware.url = "https://flakehub.com/f/NixOS/nixos-hardware/*";
    nixos-needsreboot.url = "https://codeberg.org/Mynacol/nixos-needsreboot/archive/main.tar.gz";
    nixos-needsreboot.inputs.nixpkgs.follows = "nixpkgs";
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    nix-index-database.url = "github:Mic92/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
    # Ansible playbooks-as-Nix, used to manage non-NixOS hosts (Bazzite, DietPi) — see hosts/nixable/
    nixible.url = "gitlab:TECHNOFAB/nixible?dir=lib";
    nix-flatpak.url = "https://flakehub.com/f/gmodena/nix-flatpak/*";
    nix-snapd.url = "https://flakehub.com/f/io12/nix-snapd/*";
    nix-snapd.inputs.nixpkgs.follows = "nixpkgs";
    quickemu.url = "https://flakehub.com/f/quickemu-project/quickemu/*";
    quickemu.inputs.nixpkgs.follows = "nixpkgs";
    quickgui.url = "https://flakehub.com/f/quickemu-project/quickgui/*";
    quickgui.inputs.nixpkgs.follows = "nixpkgs";
    sops-nix.url = "https://flakehub.com/f/Mic92/sops-nix/0.1.887.tar.gz";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    # Handy (cjpais/Handy) — offline speech-to-text. Not in nixpkgs; upstream
    # ships its own flake (package + nixosModule), used on xlt2-s via
    # hosts/nixos/xlt2-s/apps.nix. Follows nixpkgs so it builds against the
    # same toolchain as the host (bun2nix follows too).
    # Brother P-touch label printer CLI + GUI (not in nixpkgs). Used on
    # xdt1-t and xlt2-s via hosts/nixos/common/ptouch.nix.
    ptouch-rs.url = "github:vowstar/ptouch-rs";
    ptouch-rs.inputs.nixpkgs.follows = "nixpkgs";

    handy.url = "github:cjpais/Handy";
    handy.inputs.nixpkgs.follows = "nixpkgs";
    handy.inputs.bun2nix.url = "github:nix-community/bun2nix/2.0.8"; # same as Handy declares; the nested overrides below otherwise leave it URL-less on CI
    handy.inputs.bun2nix.inputs.nixpkgs.follows = "nixpkgs";
    # bun2nix's flake-parts setup enumerates nix-systems/default, which includes
    # x86_64-darwin; nixpkgs 26.11 throws for that platform. Linux-only list.
    handy.inputs.bun2nix.inputs.systems.follows = "systems-linux";
    systems-linux.url = "github:nix-systems/default-linux";

    # numtide/llm-agents.nix — packages Hermes Agent CLI (`hermes`), not in
    # nixpkgs. Used on xlt1-t and xdt1-t via homemanager/users/xrs444. Does
    # NOT follow our nixpkgs, so its own pinned toolchain keeps matching
    # numtide's binary cache (follows would force local rebuilds).
    llm-agents.url = "github:numtide/llm-agents.nix";
  };

  outputs =
    { self, ... }@inputs:
    let
      inherit (self) outputs;
      stateVersion = "25.05";

      # Import overlays as a list from a single file
      allOverlays = import ./overlays/all.nix { inherit inputs; };

      # Unified host definitions with role-based service assignments
      hosts = {
        xsvr1 = {
          user = "thomas-local";
          platform = "x86_64-linux";
          type = "nixos";
          generateManCache = true;
          roles = [
            "kvm"
            "nfs-server"
            "samba"
            "zfs"
            "zfs-replication-source"
            "iprouting"
            "talos"
            "kanidm-primary"
            "letsencrypt-primary"
            "tailscale-package"
            "monitoring-server"
            "github-runner"
            "auto-upgrade"
            "state-backup"
            "state-backup-target"
          ];
        };
        xsvr2 = {
          user = "thomas-local";
          platform = "x86_64-linux";
          type = "nixos";
          generateManCache = true;
          roles = [
            "kvm"
            "zfs"
            "zfs-replication-target"
            "iprouting"
            "talos"
            "kanidm-replica"
            "letsencrypt-host"
            "tailscale-package"
            "monitoring-client"
            "auto-upgrade"
            "state-backup"
          ];
        };
        xsvr3 = {
          user = "thomas-local";
          platform = "x86_64-linux";
          type = "nixos";
          generateManCache = true;
          desktop = "xfce";
          roles = [
            "kvm"
            "iprouting"
            "talos"
            "letsencrypt-host"
            "tailscale-package"
            "monitoring-client"
            "auto-upgrade"
            "state-backup"
          ];
        };
        xsvr4 = {
          user = "thomas-local";
          platform = "x86_64-linux";
          type = "nixos";
          generateManCache = true;
          desktop = "xfce";
          roles = [
            "kvm"
            "iprouting"
            "talos"
            "letsencrypt-host"
            "tailscale-package"
            "monitoring-client"
            "auto-upgrade"
            "state-backup"
          ];
        };
        xts1 = {
          user = "thomas-local";
          platform = "aarch64-linux";
          type = "nixos";
          enableHomeManager = false;
          roles = [
            "letsencrypt-host"
            "monitoring-client"
            "auto-upgrade"
            "state-backup"
          ];
        };
        xidm1 = {
          user = "thomas-local";
          platform = "aarch64-linux";
          type = "nixos";
          enableHomeManager = false;
          roles = [
            "kanidm-replica"
            "letsencrypt-host"
            "monitoring-client"
            "state-backup"
            # Deliberately no "auto-upgrade": this is a 1.9GB-RAM/SD-card ARM
            # SBC. Its local auto-upgrade timer evaluating the full ~18-host
            # flake plus occasionally falling back to local compilation (not
            # every derivation always sits in the nixcache substituter) pushed
            # load avg past 9 and left it swapping/IO-starved for extended
            # periods, which made CI's deploy-rs push see it as UNREACHABLE —
            # explaining ~6 weeks stuck on one generation. Push-only from here.
          ];
        };
        xcomm1 = {
          user = "thomas-local";
          platform = "x86_64-linux";
          type = "nixos";
          desktop = "niri-xcomm1";
          roles = [
            "letsencrypt-host"
            "monitoring-client"
            "state-backup"
          ];
        };
        xdt1-t = {
          user = "xrs444";
          platform = "x86_64-linux";
          type = "nixos";
          desktop = "niri";
          roles = [
            "letsencrypt-host"
            "monitoring-client"
            "auto-upgrade"
            "github-runner-standby"
            "borg-client"
          ];
        };
        xlt2-s = {
          user = "samantha";
          platform = "x86_64-linux";
          type = "nixos";
          desktop = "gnome";
          roles = [
            "monitoring-client"
            "auto-upgrade"
            "tailscale-client"
            "borg-client"
          ];
        };
        cmrpi1 = {
          user = "thomas-local";
          platform = "aarch64-linux";
          type = "nixos";
          enableHomeManager = false;
          roles = [
            "adguard"
            # Per-device Tailscale access only; site-to-site is the ER605<->Firewalla IPsec tunnel
            "tailscale-access"
            # Push-based telemetry home (replaces the pull-based monitoring-client role here)
            "alloy-cmr"
            "auto-upgrade"
          ];
        };
        xpbx1 = {
          user = "thomas-local";
          platform = "aarch64-linux";
          type = "nixos";
          enableHomeManager = false;
          roles = [
            "asterisk"
            "monitoring-client"
            "letsencrypt-host"
            "auto-upgrade"
            "state-backup"
          ];
        };
        xlt1-t-vnixos = {
          user = "xrs444";
          platform = "aarch64-linux";
          type = "nixos";
          desktop = "niri-minimal";
          roles = [ "auto-upgrade" ];
        };
        vocibuild = {
          user = "thomas-local";
          platform = "aarch64-linux";
          type = "nixos";
          enableHomeManager = false;
          # Not on .lan — reachable via vocibuild.xrs444.net (Cloudflare DNS)
          deployHostname = "vocibuild.xrs444.net";
          roles = [
            "tailscale-client"
            "monitoring-client"
            "auto-upgrade"
          ];
        };
        xlt1-t = {
          user = "xrs444";
          platform = "aarch64-darwin";
          type = "darwin";
          desktop = "aqua";
          enableHomeManager = true;
          roles = [ "tailscale-client" ];
        };
        xcog1 = {
          user = "xrs444";
          platform = "aarch64-darwin";
          type = "darwin";
          # Headless LLM server, no monitor/keyboard — no desktop/window
          # manager (was "aqua", which deployed a pointless AeroSpace tiling
          # config). See homemanager/users/xrs444/default.nix's isServer
          # gate and modules/packages-darwin/default.nix for the matching
          # trimmed package sets.
          enableHomeManager = true;
          roles = [ "tailscale-client" ];
        };
      };

      lib = import ./lib {
        inherit
          inputs
          outputs
          stateVersion
          hosts
          ;
        overlays = allOverlays;
      };

    in
    let
      allHomes = lib.mkAllHomes;
      # All NixOS configs except xsvr1, which self-deploys via nixos-rebuild in CI.
      remoteNixosConfigs = builtins.removeAttrs lib.mkAllNixosConfigs [ "xsvr1" ];
    in
    {
      homeConfigurations = allHomes;
      nixosConfigurations = lib.mkAllNixosConfigs // lib.forAllHosts lib.mkMinimalNixosConfig;
      darwinConfigurations = lib.mkAllDarwinConfigs;

      # deploy-rs deployment configuration.
      # xsvr1 is excluded — it runs nixos-rebuild switch locally in CI as the final step.
      deploy = {
        sshUser = "deploy";
        sshOpts = [
          "-4"                          # Force IPv4 — hosts like xcomm1 have many IPv6 addresses
          "-i"                          # that may be unreachable from xsvr1 (different subnet)
          "/run/secrets/deploy_private_key"
          "-o"
          "StrictHostKeyChecking=accept-new"
          "-o"
          "ConnectTimeout=30"
        ];
        nodes = builtins.mapAttrs (hostname: cfg: {
          # Cloud/remote hosts define deployHostname (e.g. Tailscale MagicDNS); LAN hosts default to .lan
          hostname = hosts.${hostname}.deployHostname or "${hostname}.lan";
          # fastConnection = false so deploy-rs passes --substitute-on-destination to nix copy.
          # Remote hosts fetch paths from http://xsvr1.lan (nixcache) where paths are signed
          # via nix.settings.secret-key-files, rather than receiving unsigned paths pushed
          # directly from the local nix store on xsvr1.
          fastConnection = false;
          profiles.system = {
            user = "root";
            # extlinux hosts (RPi, xts1) need NIXOS_INSTALL_BOOTLOADER=1 so
            # /boot/extlinux/extlinux.conf is written on every deploy — without
            # it deploy-rs runs switch-to-configuration switch without the flag
            # and the bootloader is stale after reboot. The previous attempt used
            # $PROFILE_PATH (wrong); the correct deploy-rs variable is $PROFILE.
            path =
              let
                deployLib = inputs.deploy-rs.lib.${cfg.pkgs.stdenv.hostPlatform.system};
                isExtlinux = cfg.config.boot.loader.generic-extlinux-compatible.enable or false;
              in
              if isExtlinux
              then deployLib.activate.custom cfg.config.system.build.toplevel ''
                cd /tmp
                NIXOS_INSTALL_BOOTLOADER=1 $PROFILE/bin/switch-to-configuration switch
              ''
              else deployLib.activate.nixos cfg;
            magicRollback = true;
            confirmTimeout = 180;
          };
        }) remoteNixosConfigs;
      };

      devShells = lib.forAllSystems (system: {
        default = inputs.nixpkgs.legacyPackages.${system}.mkShell {
          buildInputs = with inputs.nixpkgs.legacyPackages.${system}; [
            nixfmt
            sops
            age
            git
            inputs.deploy-rs.packages.${system}.deploy-rs # `just deploy` / `just deploy-all`
          ];
        };
        qmk = import ./shells/qmk.nix { pkgs = inputs.nixpkgs.legacyPackages.${system}; };
      });

      checks = lib.forAllSystems (
        system:
        let
          validHomes = inputs.nixpkgs.lib.filterAttrs (
            _: cfg: cfg ? config && cfg.config ? activationPackage
          ) (inputs.nixpkgs.lib.filterAttrs (_: cfg: cfg.pkgs.stdenv.hostPlatform.system == system) allHomes);
          homeChecks = inputs.nixpkgs.lib.mapAttrs' (name: cfg: {
            name = name;
            value = cfg.config.activationPackage;
          }) validHomes;
          # Validate deploy-rs node configuration for the current system.
          deployChecks =
            if inputs.deploy-rs.lib ? ${system} then
              inputs.deploy-rs.lib.${system}.deployChecks self.deploy
            else
              { };
        in
        homeChecks // deployChecks
      );

      nixosModules = {
        asterisk = import ./modules/services/asterisk;
        zfs = import ./modules/services/zfs;
        letsencrypt = import ./modules/services/letsencrypt;
        kanidm = import ./modules/services/kanidm;
        Samba = import ./modules/services/Samba;
        bird-bgp = import ./modules/services/bird-bgp;
        iprouting = import ./modules/services/iprouting;
        keepalived = import ./modules/services/keepalived;
        kvm = import ./modules/services/kvm;
        nfs = import ./modules/services/nfs;
        nixcache = import ./modules/services/nixcache;
        openssh = import ./modules/services/openssh;
        remotebuilds = import ./modules/services/remotebuilds;
        talos = import ./modules/services/talos;
        tailscale = import ./modules/services/tailscale;
        github-runner = import ./modules/services/github-runner;
        github-runner-standby = import ./modules/services/github-runner-standby;
      };
      formatter = lib.forAllSystems (system: inputs.nixpkgs.legacyPackages.${system}.nixfmt);

      # Nixible CLIs for non-NixOS hosts (Bazzite, DietPi) — run with `nix run .#<host>`.
      # See hosts/nixable/readme-doc.md for the underlying Ansible-as-Nix pattern.
      packages = lib.forAllSystems (
        system:
        let
          nixible_lib = inputs.nixible.lib {
            pkgs = inputs.nixpkgs.legacyPackages.${system};
            lib = inputs.nixpkgs.lib;
          };
        in
        {
          # Re-export deploy-rs's own CLI so CI (and anyone else) can invoke it via
          # `nix run .#deploy-rs -- ...` / `nix build .#deploy-rs` instead of the bare
          # flake ref `deploy-rs#deploy-rs`. That bare form evaluates deploy-rs's OWN
          # checked-in flake.lock (which pins its own, unrelated nixpkgs) rather than
          # our flake.lock's copy — so it does NOT pick up this repo's
          # `deploy-rs.inputs.nixpkgs.follows = "nixpkgs"` fix for the crates.io 403
          # (--inputs-from only patches registry/indirect lookups made *during*
          # evaluation, it doesn't override a flake's own already-locked inputs).
          # Confirmed empirically: `nix build --inputs-from . deploy-rs#deploy-rs`
          # still fetched from the dead `crates.io/api/v1` endpoint and 403'd, while
          # `inputs.deploy-rs.packages.${system}.default` (this) correctly resolved
          # to static.crates.io and built.
          deploy-rs = inputs.deploy-rs.packages.${system}.default;

          xdt2-g = nixible_lib.mkNixibleCli ./hosts/nixable/xdt2-g/default.nix;
          xdt3-r = nixible_lib.mkNixibleCli ./hosts/nixable/xdt3-r/default.nix;
          xdash1 = nixible_lib.mkNixibleCli ./hosts/nixable/xdash1/default.nix;
          xfw = nixible_lib.mkNixibleCli ./hosts/nixable/xfw/default.nix;
          # CMR site NAS (Synology DS923+): node_exporter container for the CMR collector.
          # Run `nix run .#cmrnas -- --ask-become-pass` (DSM sudo needs a password).
          cmrnas = nixible_lib.mkNixibleCli ./hosts/nixable/cmrnas/default.nix;
          # Newly wired in 2026-08-17 — default.nix existed but was never registered here,
          # so it silently drifted from the hand-maintained playbook.yml/inventory.yml this
          # switch was actually deployed from. Now a faithful mirror of playbook.yml. Needs
          # ANSIBLE_TERMINAL_PLUGINS/ANSIBLE_CLICONF_PLUGINS env vars pointed at
          # hosts/nixable/xswcore/plugins/{terminal,cliconf} to work — the justfile recipes
          # set these; verify `nix run .#xswcore` end-to-end before retiring the old
          # playbook.yml-based recipes.
          xswcore = nixible_lib.mkNixibleCli ./hosts/nixable/xswcore/default.nix;
        }
      );

      overlays = {
        kanidm = import ./overlays/kanidm.nix { inherit inputs; };
        pkgs = import ./overlays/pkgs.nix { inherit inputs; };
        unstable = import ./overlays/unstable.nix { inherit inputs; };
      };
    };
}

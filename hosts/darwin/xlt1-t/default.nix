{
  hostname,
  pkgs,
  lib,
  ...
}:
{
  imports = [
    ../default.nix
  ];

  # Host-specific configuration for xlt1-t (MacBook)
  networking.hostName = hostname;
  networking.computerName = hostname;
  system.primaryUser = "xrs444";

  # macOS-specific settings
  system.defaults = {
    menuExtraClock.Show24Hour = true;
    dock = {
      autohide = true;
      orientation = "left";
      tilesize = 36;
      largesize = 48;
      scroll-to-open = true;
      persistent-apps = [
        "/Users/xrs444/Applications/Home Manager Apps/Visual Studio Code.app"
        "/Users/xrs444/Applications/Home Manager Apps/Zed.app"
        "/Applications/Firefox.app"
        "/Applications/WezTerm.app"
      ];
    };
    controlcenter = {
      BatteryShowPercentage = true;
    };
    finder = {
      AppleShowAllExtensions = true;
      ShowStatusBar = true;
      _FXShowPosixPathInTitle = true;
      FXPreferredViewStyle = "clmv";
      AppleShowAllFiles = true;
      FXRemoveOldTrashItems = true;
      ShowExternalHardDrivesOnDesktop = false;
      ShowPathbar = true;
      ShowRemovableMediaOnDesktop = false;
    };
    NSGlobalDomain = {
      AppleShowAllExtensions = true;
      AppleShowAllFiles = true;
      AppleInterfaceStyle = "Dark";
      InitialKeyRepeat = 14;
      KeyRepeat = 1;
    };
  };

  # Remote builders configuration
  nix.buildMachines = [
    {
      hostName = "xsvr1.lan";
      sshUser = "builder";
      sshKey = "/Users/xrs444/.ssh/builder_key";
      systems = [
        "x86_64-linux"
        # aarch64-linux removed 2026-09-16: xsvr1's QEMU emulation
        # (modules/services/remotebuilds/default.nix's isQemuBuilder) was
        # disabled fleet-wide to force all aarch64-linux building onto
        # vocibuild exclusively (see that file's 2026-09-16 comment) — xsvr1
        # no longer advertises aarch64-linux at all, so leaving it here just
        # produces "failed to start SSH master connection" / "Failed to find
        # a machine for remote build" for anything needing it (confirmed via
        # `nix flake check`: checks.aarch64-darwin.deploy-activate/
        # deploy-schema, which actually build an aarch64-linux artifact,
        # not just evaluate one). vocibuild (below) now covers this.
        #
        # i686-linux still comes from xsvr1 via extra-platforms (native
        # execution on its x86_64 kernel, no QEMU needed) — required for
        # xdt1-t's 32-bit NVIDIA/EGL-Wayland driver closure (pulls in an
        # i686 moreutils build).
        "i686-linux"
      ];
      maxJobs = 8;
      speedFactor = 2;
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
    }
    {
      # vocibuild: Oracle Cloud A1 Flex (4 OCPUs, Neoverse N1), native
      # aarch64-linux, no QEMU. Added 2026-09-16 alongside disabling xsvr1's
      # QEMU aarch64 emulation (see xsvr1 entry above and
      # modules/services/remotebuilds/default.nix) — this Mac's own
      # `builder_key` already authenticates against vocibuild's `builder`
      # user (same key deployed fleet-wide via
      # modules/services/remotebuilds/default.nix's builder_private_key
      # secret), confirmed directly via `ssh -i builder_key
      # builder@vocibuild.xrs444.net`.
      hostName = "vocibuild.xrs444.net";
      sshUser = "builder";
      sshKey = "/Users/xrs444/.ssh/builder_key";
      systems = [ "aarch64-linux" ];
      maxJobs = 4;
      speedFactor = 6;
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
    }
  ];
  nix.distributedBuilds = true;

  # Manual PAM configuration for Touch ID (if needed)
  environment.etc."pam.d/sudo_local".text = ''
    # Written by nix-darwin for Touch ID support
    auth       sufficient     pam_tid.so
  '';

  programs.zsh.enable = true;
  programs.zsh.shellInit = ''
    # Nix
    if [ -e '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh' ]; then
      . '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh'
    fi
    # End Nix
  '';

  programs.fish.enable = true;
  programs.fish.shellInit = ''
    # Nix
    if test -e '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.fish'
      source '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.fish'
    end
    # End Nix

    # Add user's nix profile to PATH for Home Manager packages
    fish_add_path --prepend --global $HOME/.nix-profile/bin

    # Set environment variables for xrs444
    set -gx EDITOR micro
    set -gx BROWSER firefox
    set -gx SOPS_AGE_KEY_FILE $HOME/.config/sops/age/keys.txt
    set -gx KUBECONFIG $HOME/k8s/kubeconfig
    set -gx TALOSCONFIG $HOME/k8s/talosconfig
  '';
  programs.fish.shellAliases = {
    nix-sh = "fish $HOME/.local/bin/nix-sh.fish";
  };
  programs.fish.interactiveShellInit = ''
    # Initialize atuin for fish (only if not already initialized)
    if command -v atuin > /dev/null; and not set -q ATUIN_SESSION
      atuin init fish | source
    end
  '';

  environment.shells = with pkgs; [
    bashInteractive
    zsh
    fish
  ];

  # Time Machine — register xsvr1 Samba share as backup destination.
  # Manual first-time prerequisite (once, before rebuilding):
  #   1. Finder → Go → Connect to Server → smb://xsvr1.lan/tm_xlt1-t
  #   2. Authenticate with xrs444 Samba password, check "Remember in Keychain"
  # After that the activation script runs on every rebuild and is a no-op if
  # the destination is already configured.
  # printer-xprn2 and timemachine used to be their own named
  # system.activationScripts.<name> entries, but activation-scripts.nix only
  # splices a fixed list of names into the real activation script (bug-1060)
  # -- an unlisted name like these type-checks and shows up under
  # config.system.activationScripts, but darwin-rebuild switch silently never
  # runs it. Folded into postActivation (via mkAfter, matching every upstream
  # nix-darwin module's own extension pattern) so they actually execute. Same
  # fix already applied to xcog1's printer-xprn2/timemachine/signNixBinaries.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    # xprn2 network printer (HP Color LaserJet Pro MFP M281cdw). Driverless
    # IPP Everywhere queue — macOS's built-in AirPrint stack needs no PPD.
    # Idempotent check-then-act, same pattern as the Time Machine block below.
    # Device URI must be the raw IP, not xprn2.lan: the printer's embedded
    # cupsd validates the HTTP Host header and rejects anything but its own
    # IP with a generic 400 (confirmed 2026-08-30 -- see nix/modules/services/
    # printing/default.nix for the full diagnosis).
    if /usr/bin/lpstat -p xprn2 >/dev/null 2>&1; then
      echo "printer xprn2 already configured"
    else
      /usr/sbin/lpadmin -p xprn2 -E \
        -v ipp://172.18.5.1/ipp/print -m everywhere \
        -D "HP Color LaserJet Pro MFP M281cdw" || true
      /usr/sbin/lpadmin -d xprn2 || true
    fi

    if /usr/bin/tmutil destinationinfo 2>&1 | /usr/bin/grep -q "tm_xlt1-t"; then
      echo "Time Machine destination already configured"
    else
      /usr/bin/tmutil setdestination -ap "smb://xrs444@xsvr1.lan/tm_xlt1-t" || true
    fi
  '';

  # xsvr1 ingest drop folders as SMB network volumes.
  # Finder mounts these under /Volumes/ at login so they appear in the GUI sidebar
  # and are accessible as /Volumes/<share-name> in Terminal.
  # Credentials are read from Keychain — one-time manual prerequisite:
  #   Finder → Go → Connect to Server → smb://xsvr1.lan/ingest-documents
  #   Authenticate as xrs444, check "Remember this password in my keychain"
  # macOS stores the credential per-server, so all subsequent shares auth silently.
  launchd.user.agents."xsvr1-smb-mounts" = {
    serviceConfig = {
      ProgramArguments = [
        "/bin/bash"
        "-c"
        ''
          sleep 5
          for share in ingest-documents ingest-ebooks ingest-3dmodels ingest-games ingest-movies ingest-tvshows ingest-music scans; do
            /usr/bin/osascript -e 'tell application "Finder" to mount volume "smb://xrs444@xsvr1.lan/'"$share"'"' 2>/dev/null || true
          done
        ''
      ];
      RunAtLoad = true;
      KeepAlive = false;
      StandardErrorPath = "/tmp/xsvr1-smb-mounts.stderr";
      StandardOutPath = "/tmp/xsvr1-smb-mounts.stdout";
    };
  };

  # Start atuin daemon as a LaunchAgent for the user
  launchd.user.agents.atuin-daemon = {
    serviceConfig = {
      ProgramArguments = [
        "${pkgs.unstable.atuin}/bin/atuin"
        "daemon"
      ];
      KeepAlive = true;
      RunAtLoad = true;
      StandardErrorPath = "/tmp/atuin-daemon.stderr";
      StandardOutPath = "/tmp/atuin-daemon.stdout";
    };
  };
}

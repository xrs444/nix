# Summary: NixOS module for self-hosted GitHub Actions runner, enabling CI builds on xsvr1.
{
  hostRoles ? [ ],
  config,
  lib,
  pkgs,
  ...
}:
let
  hasRole = lib.elem "github-runner" hostRoles;
in
lib.mkIf hasRole {
  sops.secrets.github_runner_token = {
    sopsFile = ../../../secrets/github-runner-token.yaml;
    key = "github_runner_token";
  };

  # Windmill API token for the Vulnix workflow's "Feed Hermes-T kanban" step
  # (POSTs findings to f/sre/vulnix-kanban). Read from /run/secrets by the runner
  # (user builder; ReadOnlyPaths includes /run/secrets), so no GitHub repo secret.
  sops.secrets.windmill_vulnix_token = {
    sopsFile = ../../../secrets/windmill-vulnix-token.yaml;
    key = "windmill_vulnix_token";
    owner = "builder";
    mode = "0400";
  };

  # Oneshot service that applies the xsvr1 NixOS config from the current checkout.
  #
  # Triggered by the path unit below — no polkit or systemctl call from the builder
  # user required. The CI step simply creates the permit token file; systemd watches
  # for it and starts this service automatically.
  #
  # Guard: ExecStartPre consumes the token atomically. Any stale invocation without
  # a token exits immediately without touching the system.
  #
  # NOTE: token path must NOT be in /tmp — PrivateTmp=true gives the runner a private
  # tmpfs invisible to this service. Similarly, PrivateMounts=true (disabled below)
  # would prevent host-visible inotify events even for bind-mounted paths.
  systemd.services.nixos-rebuild-ci = {
    description = "Apply NixOS configuration for xsvr1 (CI self-deploy)";
    after = [ "network.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = false;
      ExecStartPre = "/bin/sh -c 'test -f /zfs/nixcache/builds/github-runner/nixos-rebuild-ci-permitted && rm -f /zfs/nixcache/builds/github-runner/nixos-rebuild-ci-permitted || { echo \"nixos-rebuild-ci: no permit token — refusing to run\"; exit 1; }'";
      # Fetch from GitHub directly rather than the local runner checkout.
      # The local checkout is owned by the github-runner user; nix (via libgit2) refuses
      # to open a git repo not owned by the current process user (root), and libgit2 does
      # not respect GIT_CONFIG_COUNT/safe.directory env vars — only the git binary does.
      # Fetching from GitHub avoids the ownership issue entirely. The commit is the same:
      # CI pushes the commit, builds it, then drops the permit token.
      ExecStart = "/run/current-system/sw/bin/nixos-rebuild switch --refresh --flake github:xrs444/nix#xsvr1";
      User = "root";
    };
  };

  # Path unit that watches for the permit token and starts nixos-rebuild-ci.service
  # automatically. The CI step only needs to `touch` the token — no D-Bus/systemctl
  # call from the sandbox-restricted builder user required.
  systemd.paths.nixos-rebuild-ci = {
    description = "Watch for CI nixos-rebuild permit token";
    wantedBy = [ "multi-user.target" ];
    pathConfig = {
      PathExists = "/zfs/nixcache/builds/github-runner/nixos-rebuild-ci-permitted";
      Unit = "nixos-rebuild-ci.service";
    };
  };

  # Throttle builds so CI and remote-builder work can't starve the Talos
  # control-plane VM (v-k8s-xsvr1) that shares this host. Observed 2026-11-23:
  # host load ~29 on 16 threads with ~40% iowait and zram swap in use, and the
  # VM's kubelet dropped to NotReady. Weights (not hard caps) so builds still use
  # idle CPU/IO and only back off under contention; MemoryHigh is a soft limit
  # that forces reclaim from builds rather than pushing the VM into swap.
  # Starting values — tune from observed load.
  systemd.services.nix-daemon.serviceConfig = {
    CPUWeight = 20;
    IOWeight = 20;
    MemoryHigh = "12G";
    Nice = 10;
  };
  systemd.services."github-runner-xsvr1-builder".serviceConfig = {
    CPUWeight = 20;
    IOWeight = 20;
  };
  nix.settings = {
    max-jobs = 4;
    cores = 4;
  };

  services.github-runners.xsvr1-builder = {
    enable = true;
    url = "https://github.com/xrs444/nix";
    tokenFile = config.sops.secrets.github_runner_token.path;
    user = "builder";
    group = "builders";
    workDir = "/zfs/nixcache/builds/github-runner";
    extraLabels = [
      "nixos"
      "x86_64-linux"
      "builder"
    ];
    extraPackages = with pkgs; [
      git
      nix
      curl
      jq
      coreutils
      bash
      openssh
      wakeonlan
    ];
    serviceOverrides = {
      # Ensure the runner has access to nix daemon
      SupplementaryGroups = [ "nixbld" ];
      # Allow writing to the nix binary cache and the runner workDir.
      # NOTE: serviceOverrides.ReadWritePaths replaces the module default (which includes
      # workDir), so both paths must be listed explicitly here.
      ReadWritePaths = [
        "/var/lib/nixcache/cache"
        "/zfs/nixcache/builds/github-runner"
      ];
      # Grant read access to sops secrets (deploy key lives at /run/secrets/deploy_private_key;
      # ProtectHome=true blocks /home/builder/.ssh/ so the key must not live there)
      ReadOnlyPaths = [ "/run/secrets" ];
      # Auto-restart on failure (default is Restart=no which requires manual intervention)
      Restart = lib.mkForce "on-failure";
      RestartSec = "30s";
      # PrivateMounts=true (module default) creates an isolated mount namespace.
      # File creation inside this namespace does NOT generate inotify events visible
      # to systemd's nixos-rebuild-ci.path unit on the host, so the CI deploy trigger
      # never fires. Disabling it allows host-visible file creation while retaining
      # all other restrictions (CapabilityBoundingSet=, PrivateUsers=true,
      # RestrictNamespaces=true, InaccessiblePaths on secrets).
      PrivateMounts = lib.mkForce false;
    };
  };

  # Ensure the working directory exists
  systemd.tmpfiles.rules = [
    "d /zfs/nixcache/builds/github-runner 0775 builder builders -"
  ];
}

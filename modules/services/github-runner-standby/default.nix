# Summary: Standby GitHub Actions runner (label "standby") for emergency deploys when xsvr1 is down.
#
# xsvr1 hosts the only regular runner (modules/services/github-runner, labels nixos/builder). If
# xsvr1 is down, nothing deploys. This registers a second runner on a different host (xdt1-t)
# under a DISTINCT label so normal workflows (runs-on [self-hosted, nixos, builder]) never land
# here — jobs only run when .github/workflows/deploy-standby.yml is dispatched by hand.
#
# Relies on the host also being a remotebuilds builder (xdt1-t is in buildHosts): that module
# already provides the `builder` user, `builders` group, /run/secrets/deploy_private_key and
# /run/secrets/nixcache_signing_key (see modules/services/remotebuilds). Assert below if not.
{
  hostRoles ? [ ],
  config,
  lib,
  ...
}:
let
  hasRole = lib.elem "github-runner-standby" hostRoles;
in
lib.mkIf hasRole {
  assertions = [
    {
      assertion = config.sops.secrets ? deploy_private_key && config.sops.secrets ? nixcache_signing_key;
      message = "github-runner-standby needs the deploy and cache-signing keys from modules/services/remotebuilds (host must be in buildHosts).";
    }
  ];

  # Registration PAT (same token file the xsvr1 runner uses; xdt1-t is a sops recipient).
  sops.secrets.github_runner_token = {
    sopsFile = ../../../secrets/github-runner-token.yaml;
    key = "github_runner_token";
    owner = "root";
    mode = "0400";
  };

  services.github-runners.standby = {
    enable = true;
    name = "${config.networking.hostName}-standby";
    url = "https://github.com/xrs444/nix";
    tokenFile = config.sops.secrets.github_runner_token.path;
    user = "builder";
    group = "builders";
    # Distinct label: workflows select it explicitly; "builder" is deliberately NOT included.
    extraLabels = [
      "standby"
      "x86_64-linux"
    ];
    # A desktop that is often off: don't treat a restart as a new runner registration.
    replace = true;
    serviceOverrides = {
      SupplementaryGroups = [ "nixbld" ];
      # Deploy + cache-signing keys (both under /run/secrets).
      ReadOnlyPaths = [ "/run/secrets" ];
      Restart = lib.mkForce "on-failure";
      RestartSec = "30s";
      # Interactive desktop: never let CI starve it.
      CPUWeight = 20;
      IOWeight = 20;
    };
  };
}

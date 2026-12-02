# Summary: NixOS module for Talos, configures firewall and trusted interfaces for Talos cluster hosts.
{
  hostRoles ? [ ],
  lib,
  ...
}:
let
  hasRole = lib.elem "talos" hostRoles;

in
{
  config = lib.mkIf hasRole {
    networking.firewall = {
      trustedInterfaces = [
        "bond0.22"
        "bond0.21"
        "bond0.17"
        "bond0.16"
      ];
      # Talos apid/trustd (50000/50001) run inside the Talos VMs, which sit on the
      # trusted bridge/VLAN interfaces above, so they need no host firewall rule.
      # Nothing on the host listens on 80 (nixcache opens it where it is needed).
      # 443 is kept: hosts without their own 443 opener have not been confirmed unused.
      allowedTCPPorts = [
        443
      ];
    };
  };
}

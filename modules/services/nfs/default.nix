# Summary: NixOS module for NFS server, enables NFS and configures exports and firewall for hosts with the "nfs-server" role.
# Previously imported unconditionally, which put an NFS server with a wildcard
# export (*(rw)) and open NFS ports on every host. Only xsvr1 serves NFS; its
# scoped exports live in hosts/nixos/xsvr1/shares.nix. NFS clients need none of this.
{
  hostname,
  hostRoles ? [ ],
  lib,
  ...
}:
let
  hasRole = lib.elem "nfs-server" hostRoles;
in
{
  imports = lib.optional (builtins.pathExists (./. + "/${hostname}.nix")) ./${hostname}.nix;

  config = lib.mkIf hasRole {
    services.nfs.server = {
      enable = true;
      createMountPoints = true;
      # Hosts must define their own scoped exports; never export to *.
      exports = lib.mkDefault "";
    };
    services.rpcbind.enable = true;

    networking.firewall.allowedTCPPorts = [
      2049 # NFS
      111 # RPC portmapper
      20048 # NFS mountd
      32765 # statd
      32767 # mountd
      32769 # lockd
    ];
    networking.firewall.allowedUDPPorts = [
      2049 # NFS
      111 # RPC portmapper
      20048 # NFS mountd
      32765 # statd
      32767 # mountd
      32769 # lockd
    ];
  };
}

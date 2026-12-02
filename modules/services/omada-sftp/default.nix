# Summary: NixOS module for SFTP-only Omada controller backups, per-host config in <hostname>.nix.
{
  hostname,
  lib,
  ...
}:
{
  imports = lib.optional (builtins.pathExists (./. + "/${hostname}.nix")) ./${hostname}.nix;
}

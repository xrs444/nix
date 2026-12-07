# Summary: NixOS module for common packages, imports submodules and adds system-wide utilities.
{
  pkgs,
  lib,
  ...
}:

let
  currentDir = ./.;
  hasDefaultNix =
    name: type: type == "directory" && builtins.pathExists (currentDir + "/${name}/default.nix");
  directories = lib.filterAttrs hasDefaultNix (builtins.readDir currentDir);
  importDirectory = name: import (currentDir + "/${name}");
in
{
  imports = lib.mapAttrsToList (name: _: importDirectory name) directories;

  config = {
    environment.systemPackages = with pkgs; [
      openssl
      micro
      sops
      git
      just # Command runner for project-specific commands
      gh # GitHub CLI
      jq # JSON processor
      bind # DNS utilities (dig, host, nslookup)
      nix-output-monitor # nom / nom-build / nom-shell: readable nix build progress
    ] ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      traceroute # Network path tracing utility (macOS has built-in traceroute)
      smartmontools # SMART disk health monitoring (smartctl)
      usbutils # lsusb
    ];
  };
}

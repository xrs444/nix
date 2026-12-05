# Summary: Extra desktop apps for xlt2-s — Handy (speech-to-text), harper (grammar checker), OpenDeck (stream-controller manager, Flatpak).
{ inputs, pkgs, ... }:
{
  imports = [
    inputs.handy.nixosModules.default
    inputs.nix-flatpak.nixosModules.nix-flatpak
  ];

  # Handy: not in nixpkgs, built from upstream's flake. The module only adds a
  # uinput udev rule (group "input"); samantha is deliberately NOT added to the
  # input group (see homemanager/users/samantha/default.nix voxtype comment).
  programs.handy.enable = true;

  environment.systemPackages = [ pkgs.harper ];

  # OpenDeck isn't in nixpkgs; Flathub is its supported distribution.
  services.flatpak = {
    enable = true;
    packages = [
      {
        appId = "me.amankhanna.opendeck";
        origin = "flathub";
      }
    ];
  };
}

# Summary: Extra desktop apps for xlt2-s — Handy (speech-to-text), harper (grammar checker), OpenDeck (stream-controller manager, Flatpak).
{ inputs, pkgs, ... }:
{
  imports = [
    inputs.handy.nixosModules.default
    inputs.nix-flatpak.nixosModules.nix-flatpak
  ];

  # Handy: not in nixpkgs, built from upstream's flake. The module only adds a
  # uinput udev rule (group "input"); samantha is deliberately NOT added to the
  # input group (it would let any process read every keystroke).
  programs.handy.enable = true;
  # Upstream's flake predates nixpkgs 26.11, where tauri/sqlx's -lsqlite3 no
  # longer arrives via another build input: link fails ("cannot find -lsqlite3").
  programs.handy.package = inputs.handy.packages.${pkgs.stdenv.hostPlatform.system}.handy.overrideAttrs (old: {
    buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.sqlite ];
  });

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

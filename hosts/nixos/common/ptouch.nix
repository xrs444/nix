# Summary: Brother P-touch label printer tools (ptouch-rs CLI + GUI) and USB udev rule.
{ inputs, pkgs, ... }:
let
  ptouch = inputs.ptouch-rs.packages.${pkgs.stdenv.hostPlatform.system};
in
{
  environment.systemPackages = [
    ptouch.ptouch-cli
    ptouch.ptouch-gui
  ];

  # Grants the logged-in seat user (uaccess) access to the printer without root.
  services.udev.packages = [ ptouch.ptouch-cli ];
}

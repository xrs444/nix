# Summary: Unified Tailscale VPN module supporting client and package-only configurations.
{
  hostRoles ? [ ],
  isWorkstation ? false,
  lib,
  pkgs,
  username,
  ...
}:
let
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

  # Role-based configuration - roles come from flake.nix host definitions
  isPackageOnly = lib.elem "tailscale-package" hostRoles;
  isClient = lib.elem "tailscale-client" hostRoles;
  # Per-device access only: reachable on the tailnet (SSH etc.) but takes no
  # subnet routes, advertises none, and leaves DNS alone. Used where all
  # site-to-site traffic is carried by another tunnel (cmrpi1: IPsec) and a
  # Tailscale route would create asymmetric paths.
  isAccess = lib.elem "tailscale-access" hostRoles;

  enableTailscale = isPackageOnly || isClient || isAccess;
in
{
  config = lib.mkMerge [
    # Package-only configuration (for hosts that need tailscale CLI but manage service externally)
    (lib.mkIf (enableTailscale && isPackageOnly) {
      environment.systemPackages = with pkgs; [ tailscale ];
    })

    # Access-only configuration (no routes in, none out, no DNS takeover)
    (lib.mkIf (isAccess && !isDarwin) {
      services.tailscale = {
        enable = true;
        useRoutingFeatures = "none";
        extraUpFlags = [
          "--operator=${username}"
          "--accept-routes=false"
          "--accept-dns=false"
          "--advertise-routes="
          "--advertise-exit-node=false"
        ];
        extraSetFlags = [
          "--operator=${username}"
          "--accept-routes=false"
          "--accept-dns=false"
          "--advertise-routes="
          "--advertise-exit-node=false"
        ];
      };
      environment.systemPackages = [ pkgs.tailscale ];
    })

    # Standard client configuration
    (lib.mkIf (enableTailscale && isClient) {
      services.tailscale = lib.mkMerge [
        { enable = true; }
        # Only on NixOS hosts (Darwin doesn't support these options)
        (lib.mkIf (!isDarwin) {
          extraUpFlags = [
            "--operator=${username}"
            "--accept-routes"
          ];
          extraSetFlags = [
            "--operator=${username}"
            "--accept-routes"
          ];
        })
      ];

      environment.systemPackages =
        with pkgs;
        [
          tailscale
        ]
        ++ lib.optionals isWorkstation [ trayscale ];
    })
  ];
}

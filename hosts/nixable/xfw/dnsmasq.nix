# Renders Firewalla's /home/pi/.firewalla/config/dnsmasq_local/xrs444.conf.
# Every per-VLAN FireRouter dnsmasq instance includes that dir via conf-dir=
# (confirmed live: ~/firerouter/etc/dnsmasq.dns.bond0.*.conf), so this one
# file is the whole internal-DNS source of truth. Edit the lists below, then:
#   nix run .#xfw -- --tags dnsmasq
# Records not listed here are DROPPED on deploy — the file is fully managed.
let
  traefik = "172.21.0.2";

  # name (without .xrs444.net) -> Traefik LB IP
  traefikHosts = [
    "apprise" "atuin" "audiobookshelf" "booklore" "borgwarehouse" "cups"
    "crafty" "loki" "element" "garage" "home" "immich" "jellyfin" "jitsi"
    "linkwarden" "longhorn" "lubelogger" "manyfold" "matrix" "mealie"
    "netbox" "seatable" "ntfy" "paperless" "romm" "rustdesk" "s3" "tdarr"
    "traefik" "synapse" "warpgate" "termix" "syncthing" "radarr" "sonarr"
    "lidarr" "grafana" "prometheus" "windmill" "hermes-t" "hermes-s"
    "hindsight" "hermes-k" "vikunja" "radicale" "mcp" "scanopy" "supernote"
  ];

  # name (FQDN) -> IP, for everything not behind Traefik
  other = {
    "omada.xrs444.net" = "172.21.0.7";
    "nixcache.xrs444.net" = "172.20.1.10";
    "idm.xrs444.net" = "172.20.1.110";
    "xrs444-k8s.x.xrs444.net" = "172.20.3.100";
    "time.xrs444.net" = "172.18.10.250";
    "hass.xrs444.net" = "172.18.7.1";
    "pbx.xrs444.net" = "172.18.6.1";
    "xpbx1.xrs444.net" = "172.18.6.1";
    "cmrpi1.xrs444.net" = "192.168.0.10";
    "cmrnas.xrs444.net" = "192.168.0.11";
    "xsvr1.xrs444.net" = "172.20.1.10";
    "xsvr2.xrs444.net" = "172.20.1.20";
    "xsvr3.xrs444.net" = "172.20.1.30";
    "syncthing-sync.xrs444.net" = "172.21.0.5";
    "vocibuild.xrs444.net" = "100.104.72.47";
    "xidm1.xrs444.net" = "172.20.1.111";
    "mc.xrs444.net" = "172.21.0.8";
    "borgwarehouse-ssh.xrs444.net" = "172.21.0.12";
  };

  # zone -> upstream resolver(s). Emitted as both server= and server-high=.
  forwards = [
    { zone = "lab.xrs444.net"; ns = "172.21.0.53"; }
    # Reverse zone for the lab VLAN (PTRs live in PowerDNS, not Firewalla).
    { zone = "2.25.172.in-addr.arpa"; ns = "172.21.0.53"; }
    { zone = "corgi-squeaker.ts.net"; ns = "172.18.10.1"; }
    { zone = "corgi-squeaker.ts.net"; ns = "172.18.10.2"; }
    { zone = "ad.lab.xrs444.net"; ns = "172.21.0.11"; } # samba-dc LB
  ];

  addr = n: ip: "address=/${n}/${ip}";
  fwd = k: f: "${k}=/${f.zone}/${f.ns}";
in
  builtins.concatStringsSep "\n" (
    ["# Managed by nix/hosts/nixable/xfw/dnsmasq.nix — do not edit on the box." "# Normal Priority"]
    ++ map (h: addr "${h}.xrs444.net" traefik) traefikHosts
    ++ (builtins.attrValues (builtins.mapAttrs addr other))
    ++ ["# Servers"] ++ map (fwd "server") forwards
    ++ ["# High Priority"] ++ map (fwd "server-high") forwards
  ) + "\n"

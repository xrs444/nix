# Summary: Keeps Docker's bridge networks out of the home 172.16.0.0/12 range (applies on any host that enables Docker)
#
# Docker's built-in defaults (docker0 on 172.17.0.0/16, user-defined networks
# carved from 172.17.0.0/16 up to 172.31.0.0/16) overlap the 172.16.0.0/12
# ranges used by the home VLANs and the cluster load-balancer pool. A bridge
# network on an overlapping prefix becomes a connected route, which captures
# traffic meant for the real home network (seen on cmrpi1 2026-11-30: the
# adguardhome_default bridge on 172.18.0.0/16 swallowed 172.18.10.250, the home
# DNS server, once Tailscale's higher-priority subnet routes were turned off).
#
# Replacement ranges (checked unused in this repo: cluster service CIDR is
# 10.0.0.0/12 and 10.96.0.0/12, pods 10.244.0.0/16, WireGuard 10.10.10.0/24,
# Firewalla VPN 10.200.221.0/24 and its container net 10.95.88.128/30):
#   docker0               10.250.0.0/24
#   user-defined networks 10.251.0.0/16, carved into /24s (256 networks)
#
# Host config can override either value with a plain assignment (these are
# mkDefault). Changing them restarts Docker and recreates its networks, so
# containers with fixed addresses are re-addressed.
{ config, lib, ... }:
{
  config = lib.mkIf config.virtualisation.docker.enable {
    virtualisation.docker.daemon.settings = {
      bip = lib.mkDefault "10.250.0.1/24";
      default-address-pools = lib.mkDefault [
        {
          base = "10.251.0.0/16";
          size = 24;
        }
      ];
    };
  };
}

# Summary: Network configuration for cmrpi1 - DHCP reservation on the ER605 (192.168.0.10), systemd-networkd
{ ... }:
{
  networking = {
    # DHCP is handled by the systemd.network unit below.
    useDHCP = false;
    useNetworkd = true;
    networkmanager.enable = false;
  };

  systemd.network = {
    enable = true;
    networks."40-ethernet" = {
      matchConfig.Name = "en*";
      networkConfig.DHCP = "ipv4";
      # The DHCP server hands out this host as the primary resolver; do not use
      # DHCP-supplied DNS (networking.nameservers points at the local AdGuard).
      dhcpV4Config.UseDNS = false;
    };
  };
}

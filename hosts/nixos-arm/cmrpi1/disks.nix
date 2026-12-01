# Summary: Disk configuration for cmrpi1 - 256GB SD card (Raspberry Pi 4)
{ ... }:
{
  # SD card layout produced by the sdImage module (modules/sdImage/custom.nix):
  # a FAT firmware partition and an ext4 root, found by label.
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
  };

  fileSystems."/boot" = {
    device = "/dev/disk/by-label/FIRMWARE";
    fsType = "vfat";
  };

  # No swap: swap on an SD card causes I/O hangs and burns write cycles. The Pi 4
  # has 4GB of RAM, plenty for AdGuard + Alloy.
  swapDevices = [ ];
}

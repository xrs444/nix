# Summary: NixOS host configuration for xsvr2, imports hardware, boot, VM, and disk modules.
{
  lib,
  hostname,
  ...
}:
{
  imports = [
    ../../base-nixos.nix
    ../common/hardware-intel.nix
    ../common/boot.nix
    ../common/performance.nix
    ./network.nix
    ./replication.nix
    ./offsite-backup.nix
    ./vms.nix
    ./disks.nix
    ../../common
  ];

  # Add other heavy modules here as needed

  # Non-rebuildable state on xsvr2's root disk, pushed to xsvr1's ZFS
  # systembackups dataset (not xsvr2's own pool: that dataset is a syncoid
  # receive target and would be rolled back). Kanidm's online backups are
  # mirrored rather than the live replica DB. Listing from `du -sh /var/lib/*`
  # on 2026-12-02; rancher/containers/comin/libvirt are rebuildable.
  services.stateBackup = {
    remote.host = "xsvr1.lan";
    paths = [
      "/var/lib/kanidm/backups"
      "/var/lib/samba"
      "/var/lib/tailscale"
      "/var/lib/acme"
      "/etc/ssh/sops-age-key.txt"
      "/etc/ssh/ssh_host_ed25519_key"
      "/etc/ssh/ssh_host_ed25519_key.pub"
      "/etc/ssh/ssh_host_rsa_key"
      "/etc/ssh/ssh_host_rsa_key.pub"
    ];
  };

  networking.hostName = hostname;
  networking.hostId = "8f9996ca";
  networking.useNetworkd = true;
  # Temporary: Add nixcache to hosts for troubleshooting DNS issues
  networking.hosts = {
    "172.20.1.10" = [ "nixcache.xrs444.net" ];
  };

  boot = {
    # Cap ZFS ARC at 32GiB (default is ~all RAM). Uncapped, ARC competes with
    # the Talos VM's 80GiB libvirt allocation (vms.nix) for this host's 128GiB —
    # already seeing 100% zram swap utilization under normal load without a cap.
    #
    # GOTCHA (bug-1036, same issue found on xsvr1): this option only binds
    # when the zfs kernel module is *loaded* -- a `nixos-rebuild switch`
    # writes the new value to /etc/modprobe.d but can't reload zfs while the
    # pool is imported, so it silently has no effect on a running host. This
    # cap sat unapplied for xsvr2's entire 66+ day uptime (c_max stayed at
    # ~all RAM) until caught 2026-09-25. After changing this value, also set
    # it live via `echo <bytes> | sudo tee /sys/module/zfs/parameters/zfs_arc_max`
    # (runtime-writable on zfs 2.4.3) -- the config change alone only takes
    # effect on next reboot.
    extraModprobeConfig = ''
      options zfs zfs_arc_max=34359738368
    '';
    initrd = {
      availableKernelModules = [
        "mpt3sas"
        "nvme"
        "xhci_pci"
        "ahci"
        "usbhid"
        "usb_storage"
        "sd_mod"
        "dm_mod"
        "raid1"
        "md_mod"
      ];
    };
    zfs.extraPools = [
      "zpool-xsvr2"
      "zpool-xsvr2-media"
    ];
    swraid = {
      enable = true;
      mdadmConf = ''
        MAILADDR xrs444@xrs444.net
      '';
    };
  };
  nixpkgs.config.allowUnfree = true;

  # Builder-specific GC: daily schedule + automatic free-space trigger.
  # Weekly GC (base-nixos.nix) is too infrequent for a remote builder —
  # failed builds accumulate quickly and exhaust disk, causing spurious
  # ENOSPC failures on legitimate subsequent builds.
  nix.gc = {
    automatic = true;
    dates = lib.mkForce "daily";
    options = lib.mkForce "--delete-older-than 7d";
  };
  nix.settings = {
    # Trigger GC automatically if store drops below 10 GiB free,
    # stopping once 50 GiB is reclaimed. Fires mid-build if needed.
    min-free = 10737418240;  # 10 GiB
    max-free = 53687091200;  # 50 GiB
  };
}

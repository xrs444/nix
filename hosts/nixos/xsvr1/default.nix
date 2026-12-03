# Summary: NixOS host configuration for xsvr1, imports hardware, boot, disk, network, and VM modules.
{
  inputs,
  hostname,
  lib,
  ...
}:
{
  imports = [
    ../../base-nixos.nix
    ../../common
    ../common/hardware-amd.nix
    ../common/boot.nix
    ../common/performance.nix
    ./disks.nix
    ./network.nix
    ./replication.nix
    ./shares.nix
    ./tape-backup.nix
    ./vms.nix
  ];

  # Non-rebuildable state on the root mdraid, mirrored to /zfs/systembackups
  # (sanoid-snapshotted, syncoid-replicated to xsvr2). Kanidm's own 02:00
  # online backups are mirrored, not the live DB, so the copy is consistent.
  # syncoid's SSH key is not listed: it comes from sops and is re-installed on boot.
  # xsvr1 is also the receiving end for hosts without a local ZFS pool; each
  # client's SSH host public key is the only credential accepted (confined to
  # its own directory). Get one with `ssh-keyscan -t ed25519 <host>.lan`.
  services.stateBackup.receivers = {
    xsvr2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILqV1INQL4xXMLnypfJQrB/R/i+xl4UR4dWdYTa8Ghae";
    xsvr3 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE3iLniG9niDNFxK3Z3INcwqc6N6R1+2v/PfD88klFAX";
    xsvr4 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOFLFK7JqbleQCC1PbsCISLZtkG5Bf1uLY1SRfjIz+K8";
    xidm1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM0xL67aVSeg+E+jyzgzz0uMekVBjDAOzR+Z/l2B45RU";
    xpbx1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKU5QhMkhCUP+JtK213THNUByJDMKPta6bLiEA4zDMsU";
    xts1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAJ61+bV3g7btEe0V4O5/a3GScuQYGaeAWHPFM6Yx5Dz";
    xcomm1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEyOY7Lv43MdDsIuOIsGaEPusSYIe076UG2gDEFsJvuG";
  };

  services.stateBackup.paths = [
    "/var/lib/kanidm/backups"
    "/var/lib/acme"
    "/var/lib/samba"
    "/var/lib/github-runner"
    "/var/lib/tailscale"
    # This host's sops-nix age identity (base-nixos.nix: sops.age.keyFile). Every
    # secret xsvr1 decrypts depends on it; recoverable only by minting a new key
    # and re-running `sops updatekeys`, so keep a copy.
    "/etc/ssh/sops-age-key.txt"
    "/etc/ssh/ssh_host_ed25519_key"
    "/etc/ssh/ssh_host_ed25519_key.pub"
    "/etc/ssh/ssh_host_rsa_key"
    "/etc/ssh/ssh_host_rsa_key.pub"
  ];

  networking.hostName = hostname;
  networking.hostId = "0814bb9a";
  networking.useNetworkd = true;

  boot = {
    # Cap ZFS ARC at 16GiB (default is ~all RAM). Uncapped, ARC competes with
    # v-k8s-xsvr1's 24GiB libvirt allocation (vms.nix) for this host's 64GiB —
    # already seeing zram swap usage under normal load without a cap.
    #
    # GOTCHA (bug logged 2026-09-24): this option only binds when the zfs
    # kernel module is *loaded* -- a `nixos-rebuild switch` writes the new
    # value to /etc/modprobe.d but can't reload zfs while the pool is
    # imported, so it silently has no effect on a running host. The original
    # 24GiB cap committed 2026-09-02 sat unapplied for 22 days (c_max stayed
    # at ~all RAM) until this was caught. After changing this value, also set
    # it live via `echo <bytes> | sudo tee /sys/module/zfs/parameters/zfs_arc_max`
    # (runtime-writable on zfs 2.4.3) -- the config change alone only takes
    # effect on next reboot.
    extraModprobeConfig = ''
      options zfs zfs_arc_max=17179869184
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
    zfs.extraPools = [ "zpool-xsvr1-main" ];
    swraid = {
      enable = true;
      mdadmConf = ''
        MAILADDR xrs444@xrs444.net
        ARRAY /dev/md/root_fs level=raid1 num-devices=2 metadata=1.2 UUID=884cb28d:29034e8f:ceb18126:b576c244 devices=/dev/disk/by-id/ata-CT1000BX500SSD1_2432E8BE03BE-part2,/dev/disk/by-id/ata-CT1000BX500SSD1_2434E9882FC2-part2
      '';
    };
  };

  # Note: Using trusted-substituters instead of trusted-users for better security
  # See modules/services/remotebuilds/default.nix for trusted-substituters configuration
  nixpkgs.config.allowUnfree = true;

  environment.systemPackages = [
    inputs.deploy-rs.packages.x86_64-linux.deploy-rs
  ];

  # Builder-specific GC: daily schedule + automatic free-space trigger.
  # Weekly GC (base-nixos.nix) is too infrequent for a remote builder —
  # failed builds accumulate quickly and exhaust disk, causing spurious
  # ENOSPC failures on legitimate subsequent builds. Same pattern as
  # xsvr2/xsvr3/vocibuild. xsvr1 is also part of the builder pool
  # (modules/services/remotebuilds/default.nix) and the CI runner itself,
  # so it churns build sandboxes constantly.
  nix.gc = {
    automatic = true;
    dates = lib.mkForce "daily";
    options = lib.mkForce "--delete-older-than 7d";
  };
  # Dedicated scratch SSD for nix build directories (2026-12-01). The CI runner
  # on this host does full build-all runs whose nix-daemon writes (30-140 MB/s)
  # saturated the root mirror's single BX500 and stalled the Talos VM's etcd
  # fsyncs. This is the former mirror member (sdc, which had SCSI task aborts
  # and CRC errors), so it holds disposable data only. nofail: a hung or
  # missing drive must never block boot; builds simply fail until it returns.
  # Created by hand: mkfs.xfs -L nixbuild /dev/disk/by-id/ata-CT1000BX500SSD1_2434E9882FC2
  fileSystems."/var/lib/nix-build" = {
    device = "/dev/disk/by-label/nixbuild";
    fsType = "xfs";
    options = [
      "nofail"
      "noatime"
      "x-systemd.device-timeout=10s"
    ];
  };

  # The binary cache (nginx root, CI `nix copy` target, cleanup job, file://
  # substituters) also lives on the scratch SSD, bind-mounted over its existing
  # path so nothing that references /var/lib/nixcache/cache has to change.
  # It's ephemeral: CI repopulates it. If the SSD is absent the bind mount is
  # skipped (nofail) and the old directory on root is used instead -- delete
  # that old copy only after confirming `findmnt /var/lib/nixcache/cache`.
  fileSystems."/var/lib/nixcache/cache" = {
    device = "/var/lib/nix-build/nixcache";
    fsType = "none";
    options = [
      "bind"
      "nofail"
      "x-systemd.requires-mounts-for=/var/lib/nix-build"
    ];
  };
  systemd.tmpfiles.rules = [
    # Source directory for the bind mount above; same ownership as the module's
    # own rule for /var/lib/nixcache/cache (builder writes, nginx reads via group).
    "d /var/lib/nix-build/nixcache 0775 builder builder -"
  ];

  nix.settings = {
    # Build directories live on the scratch SSD above, not the root mirror.
    # GOTCHA: if the nofail mount is absent, /var/lib/nix-build is just an
    # empty directory on root, so builds silently fall back to root (and the
    # old stalls). Check `findmnt /var/lib/nix-build` after any sdc trouble.
    build-dir = "/var/lib/nix-build";

    # Trigger GC automatically if store drops below 10 GiB free,
    # stopping once 50 GiB is reclaimed. Fires mid-build if needed.
    min-free = 10737418240; # 10 GiB
    max-free = 53687091200; # 50 GiB
  };
}

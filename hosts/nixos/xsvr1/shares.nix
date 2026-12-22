{
  config,
  pkgs,
  lib,
  ...
}:

let
  net = import ../../../lib/network.nix;

  # One NFS export line: "<path> <cidr>(<opts>) <cidr>(<opts>) ...". Defaults are the safe
  # ones (rw, root_squash); no_root_squash entries are deliberate — see the status comment
  # above services.nfs.server and backlog H2.
  exportLine =
    {
      path,
      clients,
      access ? "rw",
      squash ? "root_squash",
      extra ? "",
    }:
    "${path} "
    + lib.concatMapStringsSep " " (
      cidr: "${cidr}(${access},sync,no_subtree_check,${squash}${extra})"
    ) clients;

  nfsExports = [
    {
      path = "/export";
      clients = [
        net.ciliumLb
        net.k8s
        net.officeVlan
      ];
      squash = "no_root_squash";
      extra = ",fsid=0,crossmnt";
    }
    {
      path = "/export/zfs/systembackups/longhorn";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/devicebackups";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    # 3D print library (Printventory + sorter). Every client maps to xrs444 (uid 1003,
    # gid 977 on xsvr1), so root containers can write without no_root_squash.
    {
      path = "/export/zfs/documents/3dprints";
      clients = [
        net.ciliumLb
        net.k8s
      ];
      squash = "all_squash";
      extra = ",anonuid=1003,anongid=977";
    }
    {
      path = "/export/zfs/media/ingest";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/movies";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/tvshows";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/games";
      clients = [
        net.ciliumLb
        net.k8s
      ];
      squash = "no_root_squash";
    }
    {
      path = "/export/zfs/media/audiobooks/fiction";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/audiobooks/non-fiction";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/audiobooks/adult";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/system/crafty";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/system/loki";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/systembackups/crafty";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/books/fiction";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/books/nonfiction";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/books/adult";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/books/ingest";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/users/syncthing";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/media/music";
      clients = [
        net.ciliumLb
        net.k8s
      ];
    }
    {
      path = "/export/zfs/ingest/ebooks";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/ingest/documents";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/ingest/3dmodels";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/ingest/games";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
      squash = "no_root_squash";
    }
    {
      path = "/export/zfs/ingest/movies";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/ingest/tvshows";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/ingest/music";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    {
      path = "/export/zfs/scan/scans";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
        net.officeVlan
      ];
    }
    # Scanopy daemon config (identity/API key), mounted by the privileged
    # host-network container on xfw (Firewalla) — nix/hosts/nixable/xfw/.
    # no_root_squash: the daemon process runs as root inside its container
    # (--privileged) and needs to write its config.json as root over NFS;
    # root_squash (the default elsewhere in this file) would map that to
    # "nobody" and break writes. 172.20.0.0/16 already covers xfw's k8s-VLAN
    # gateway address (172.20.3.250), so no separate CIDR is needed for it.
    {
      path = "/export/zfs/system/scanopy";
      clients = [
        net.ciliumLb
        net.k8s
      ];
      squash = "no_root_squash";
    }
    # Read-only distribution tree — arbitrary files (fonts, etc.) that must not
    # live in git. Writable to xrs444 via the "distribute" Samba share below;
    # exported read-only here so every NFS client is protected from accidental
    # writes. Export the parent so future subfolders under /zfs/distribute
    # don't each need their own export line.
    {
      path = "/export/zfs/distribute";
      clients = [
        net.ciliumLb
        net.k8s
        net.tailscale
      ];
      access = "ro";
    }
    # samba-tool AD backup tarballs, written by the samba-dc CronJob in the
    # cluster. no_root_squash: the samba-dc pod runs privileged (as root) and
    # writes the backup tar as root — root_squash would map that to "nobody"
    # and break the write, same reasoning as scanopy above.
    {
      path = "/export/zfs/systembackups/samba-dc";
      clients = [
        net.ciliumLb
        net.k8s
      ];
      squash = "no_root_squash";
    }
  ];
in
{
  # Samba passwords managed via sops — set automatically on every nixos-rebuild switch.
  # Kanidm does not store NTLM hashes, so Samba uses its own tdbsam passdb.
  # Linux session login still goes through Kanidm PAM (enablePam = true on xsvr1).
  sops.secrets.xrs444_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.samantha_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.rowan_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.greyson_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.scanner_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.homeassistant_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };
  sops.secrets.longhorn_smb_password = {
    sopsFile = ../../../secrets/samba.yaml;
  };

  # Scanner service account — exists only for Samba authentication (HP M281 printer)
  users.users.scanner = {
    isSystemUser = true;
    group = "scanner";
    shell = "${pkgs.shadow}/bin/nologin";
    description = "HP printer SMB service account";
  };
  users.groups.scanner = { };

  # Home Assistant service account — exists only for Samba authentication
  users.users.homeassistant = {
    isSystemUser = true;
    group = "homeassistant";
    shell = "${pkgs.shadow}/bin/nologin";
    description = "Home Assistant SMB service account";
  };
  users.groups.homeassistant = { };

  # Longhorn backup service account — exists only for Samba authentication
  # (replaces the former guest access to the longhorn-backups share)
  # uid/gid pinned: unpinned system users can be reassigned on rebuild if the
  # allocation order shifts, silently breaking ownership of the on-disk
  # backup tree the same way bug-969 did.
  users.users.longhorn = {
    isSystemUser = true;
    uid = 974;
    group = "longhorn";
    shell = "${pkgs.shadow}/bin/nologin";
    description = "Longhorn backup SMB service account";
  };
  users.groups.longhorn.gid = 965;

  # Avahi (mDNS) — required for Samba to advertise the Time Machine share over Bonjour.
  # Without this, macOS won't discover tm_xlt1-t as a Time Machine destination.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    publish = {
      enable = true;
      addresses = true;
      userServices = true;
    };
  };

  # NFS export status (N10; see backlog H2 for how each was verified).
  # Every export is root_squash EXCEPT these, which are deliberately no_root_squash:
  #   - /export (the fsid=0 pseudoroot) — structural, exposes no data itself.
  #   - media/games and ingest/games — romm's Dockerfile has no USER directive and no
  #     PUID/PGID support, so it is root-only upstream.
  #   - the Scanopy daemon config export below — its container runs as root (--privileged).
  # Other consumers that needed work to tolerate root_squash (borgwarehouse,
  # jellyfin, audiobookshelf, paperless-ngx) were fixed app-side in flux in H2 batch 2;
  # syncthing's entrypoint chown is non-recursive and error-tolerant, so it needed nothing.
  # documents/photos is not in `exports` at all: it is a bind mount of /zfs/documents/photos
  # onto /export/zfs/documents/photos (see the mount unit below), so it is reached through
  # the /export pseudoroot rather than exported as its own entry.
  services.nfs.server = {
    enable = true;
    createMountPoints = lib.mkForce false;
    exports = lib.concatMapStringsSep "\n" exportLine nfsExports + "\n";
  };

  # Create the bind mounts
  systemd.mounts = [
    {
      what = "/zfs/systembackups/longhorn";
      where = "/export/zfs/systembackups/longhorn";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/devicebackups";
      where = "/export/zfs/devicebackups";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/documents/photos";
      where = "/export/zfs/documents/photos";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/documents/3dprints";
      where = "/export/zfs/documents/3dprints";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/ingest";
      where = "/export/zfs/media/ingest";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/movies";
      where = "/export/zfs/media/movies";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/tvshows";
      where = "/export/zfs/media/tvshows";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/audiobooks/fiction";
      where = "/export/zfs/media/audiobooks/fiction";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/audiobooks/non-fiction";
      where = "/export/zfs/media/audiobooks/non-fiction";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/audiobooks/adult";
      where = "/export/zfs/media/audiobooks/adult";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/games";
      where = "/export/zfs/media/games";
      type = "none";
      options = "rbind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/system/crafty";
      where = "/export/zfs/system/crafty";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/system/loki";
      where = "/export/zfs/system/loki";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/systembackups/crafty";
      where = "/export/zfs/systembackups/crafty";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/systembackups/samba-dc";
      where = "/export/zfs/systembackups/samba-dc";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/books/fiction";
      where = "/export/zfs/media/books/fiction";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/books/nonfiction";
      where = "/export/zfs/media/books/nonfiction";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/books/adult";
      where = "/export/zfs/media/books/adult";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/books/ingest";
      where = "/export/zfs/media/books/ingest";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/system/scanopy";
      where = "/export/zfs/system/scanopy";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/users/syncthing";
      where = "/export/zfs/users/syncthing";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/media/music";
      where = "/export/zfs/media/music";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    # ---- Ingest bind mounts ----
    {
      what = "/zfs/ingest/ebooks";
      where = "/export/zfs/ingest/ebooks";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/documents";
      where = "/export/zfs/ingest/documents";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/3dmodels";
      where = "/export/zfs/ingest/3dmodels";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/games";
      where = "/export/zfs/ingest/games";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/movies";
      where = "/export/zfs/ingest/movies";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/tvshows";
      where = "/export/zfs/ingest/tvshows";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/ingest/music";
      where = "/export/zfs/ingest/music";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/scan/scans";
      where = "/export/zfs/scan/scans";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
    {
      what = "/zfs/distribute";
      where = "/export/zfs/distribute";
      type = "none";
      options = "bind";
      wantedBy = [ "multi-user.target" ];
      after = [ "zfs-mount.service" ];
      requires = [ "zfs-mount.service" ];
    }
  ];

  # Ensure export directory structure exists
  system.activationScripts.nfs4-export = {
    deps = [ "setupSecrets" ];
    text = ''
      mkdir -p /export/zfs/systembackups/longhorn
      mkdir -p /zfs/systembackups/homeassistant
      chown homeassistant:homeassistant /zfs/systembackups/homeassistant
      chmod 755 /zfs/systembackups/homeassistant
      mkdir -p /zfs/systembackups/longhorn
      chown longhorn:longhorn /zfs/systembackups/longhorn
      chmod 755 /zfs/systembackups/longhorn
      # samba-dc pod writes here as root (no_root_squash) — see export comment above
      mkdir -p /zfs/systembackups/samba-dc
      chown root:root /zfs/systembackups/samba-dc
      chmod 755 /zfs/systembackups/samba-dc
      mkdir -p /export/zfs/devicebackups
      mkdir -p /export/zfs/documents/photos
      mkdir -p /export/zfs/documents/3dprints
      mkdir -p /export/zfs/media/ingest
      mkdir -p /export/zfs/media/movies
      mkdir -p /export/zfs/media/tvshows
      mkdir -p /export/zfs/media/audiobooks/fiction
      mkdir -p /export/zfs/media/audiobooks/non-fiction
      mkdir -p /export/zfs/media/audiobooks/adult
      mkdir -p /export/zfs/media/games
      mkdir -p /export/zfs/system/crafty
      mkdir -p /export/zfs/system/loki
      mkdir -p /zfs/system/loki
      chown 10001:10001 /zfs/system/loki
      chmod 755 /zfs/system/loki
      mkdir -p /export/zfs/systembackups/crafty
      mkdir -p /export/zfs/systembackups/samba-dc
      mkdir -p /export/zfs/media/books/fiction
      mkdir -p /export/zfs/media/books/nonfiction
      mkdir -p /export/zfs/media/books/adult
      mkdir -p /export/zfs/media/books/ingest
      mkdir -p /export/zfs/media/music
      mkdir -p /export/zfs/ingest/ebooks
      mkdir -p /export/zfs/ingest/documents
      mkdir -p /export/zfs/ingest/3dmodels
      mkdir -p /export/zfs/ingest/games
      mkdir -p /export/zfs/ingest/movies
      mkdir -p /export/zfs/ingest/tvshows
      mkdir -p /export/zfs/ingest/music
      mkdir -p /export/zfs/scan/scans
      mkdir -p /export/zfs/system/scanopy
      mkdir -p /zfs/system/scanopy
      chown root:root /zfs/system/scanopy
      chmod 700 /zfs/system/scanopy

      # Read-only distribution tree (fonts, wallpaper, etc.) — see exports comment above.
      # iso/ holds shared VM boot media (e.g. the Talos factory ISO) so new KVM hosts
      # don't need an ad-hoc scp from whichever host happens to have a copy.
      mkdir -p /zfs/distribute/fonts
      mkdir -p /zfs/distribute/wallpaper
      mkdir -p /zfs/distribute/iso
      mkdir -p /export/zfs/distribute
      chmod 755 /zfs/distribute /zfs/distribute/fonts /zfs/distribute/wallpaper /zfs/distribute/iso

      # Ensure ZFS directories exist (created by zfs create, but mkdir -p is a no-op if present)
      mkdir -p /zfs/media/books/fiction
      mkdir -p /zfs/media/books/nonfiction
      mkdir -p /zfs/media/books/adult
      mkdir -p /zfs/media/books/ingest
      mkdir -p /export/zfs/users/syncthing
      mkdir -p /zfs/users/syncthing
      mkdir -p /zfs/media/music
      mkdir -p /zfs/ingest/ebooks
      mkdir -p /zfs/ingest/documents
      mkdir -p /zfs/ingest/3dmodels
      mkdir -p /zfs/ingest/games
      mkdir -p /zfs/ingest/movies
      mkdir -p /zfs/ingest/tvshows
      mkdir -p /zfs/ingest/music
      mkdir -p /zfs/scan/scans

      # Ensure syncthing directory has correct ownership (UID/GID 1000)
      chown -R 1000:1000 /zfs/users/syncthing
      chmod 755 /zfs/users/syncthing

      # Ensure books directories have correct ownership and permissions for booklore (GID 1000)
      chown -R :1000 /zfs/media/books/fiction
      chown -R :1000 /zfs/media/books/nonfiction
      chown -R :1000 /zfs/media/books/adult
      chown -R :1000 /zfs/media/books/ingest
      chmod 775 /zfs/media/books/fiction
      chmod 775 /zfs/media/books/nonfiction
      chmod 775 /zfs/media/books/adult
      chmod 775 /zfs/media/books/ingest

      # Ensure crafty directories have correct ownership (UID/GID 1000)
      chown -R 1000:1000 /zfs/system/crafty
      chown -R 1000:1000 /zfs/systembackups/crafty

      # Ensure /zfs/devicebackups has correct ownership for BorgWarehouse.
      # Was chowned to 1001:1001 here (stale -- likely an older version of
      # the app used that UID), which this activation script re-applied on
      # every deploy, silently reverting any manual fix. The live container
      # (flux/apps/system-services/borgwarehouse/deployment-borgwarehouse.yaml)
      # actually runs as 1000:1000 (pod securityContext.fsGroup: 1000, and
      # its fix-permissions initContainer chowns everything else to
      # 1000:1000 too) -- confirmed 2026-08-03 after this mismatch caused a
      # ~2h CrashLoopBackOff ("Volume 'repos' is not writable by UID=1000
      # GID=1000").
      chown -R 1000:1000 /zfs/devicebackups
      chmod 755 /zfs/devicebackups

      # Ingest drop-box directories: world-writable + sticky bit (trusted LAN)
      chmod 1777 /zfs/ingest/ebooks /zfs/ingest/documents /zfs/ingest/3dmodels || true
      chmod 1777 /zfs/ingest/games /zfs/ingest/movies /zfs/ingest/tvshows /zfs/ingest/music || true
      chmod 1777 /zfs/scan/scans || true

      # Media library root dirs: owned by UID/GID 1000 (linuxserver abc user)
      # Radarr/Sonarr/Lidarr run as abc (1000:1000) and need write access to move files in.
      # Only chown the directory itself, not recursively, to avoid slowness on large libraries.
      chown 1000:1000 /zfs/media/movies /zfs/media/tvshows /zfs/media/music || true
      chmod 775 /zfs/media/movies /zfs/media/tvshows /zfs/media/music || true

      # Set Samba passwords from sops secrets (idempotent)
      set_smb_pass() {
        local user="$1"
        local passfile="$2"
        id "$user" &>/dev/null || return 0
        [ -f "$passfile" ] || return 0
        printf "%s\n%s\n" "$(cat "$passfile")" "$(cat "$passfile")" \
          | ${pkgs.samba}/bin/smbpasswd -a -s "$user" 2>/dev/null || true
        ${pkgs.samba}/bin/smbpasswd -e "$user" 2>/dev/null || true
      }
      set_smb_pass xrs444   ${config.sops.secrets.xrs444_smb_password.path} || true
      set_smb_pass samantha ${config.sops.secrets.samantha_smb_password.path} || true
      set_smb_pass rowan    ${config.sops.secrets.rowan_smb_password.path} || true
      set_smb_pass greyson  ${config.sops.secrets.greyson_smb_password.path} || true
      set_smb_pass scanner        ${config.sops.secrets.scanner_smb_password.path} || true
      set_smb_pass homeassistant  ${config.sops.secrets.homeassistant_smb_password.path} || true
      set_smb_pass longhorn       ${config.sops.secrets.longhorn_smb_password.path} || true
    '';
  };

  services.nfs.settings = {
    nfsd = {
      "vers4" = "y";
      "vers4.0" = "y";
      "vers4.1" = "y";
      "vers4.2" = "y";
    };
  };

  services.samba = {
    enable = true;
    openFirewall = true;
    settings = {
      global = {
        # SMB2_02 required globally to support HP ColorLaserJet M281 scanner (uses
        # earliest SMB2 dialect). server min protocol is a global-only parameter in
        # Samba 4.x and cannot be overridden per-share.
        "server min protocol" = lib.mkForce "SMB2_02";
        # Extend base module's hosts allow to include Tailscale (100.64.0.0/10)
        "hosts allow" = lib.mkForce "${net.homeVlans} ${net.tailscale} 127.0.0.1 localhost";
      };
      "public" = {
        "path" = "/mnt/Shares/Public";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "yes";
        "create mask" = "0644";
        "directory mask" = "0755";
        "force user" = "username";
        "force group" = "groupname";
      };
      "private" = {
        "path" = "/mnt/Shares/Private";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "create mask" = "0644";
        "directory mask" = "0755";
        "force user" = "username";
        "force group" = "groupname";
      };
      "tm_xlt1-t" = {
        "path" = "/zfs/timemachine/xlt1-t";
        "valid users" = "xrs444";
        "public" = "no";
        "writeable" = "yes";
        "fruit:aapl" = "yes";
        "fruit:time machine" = "yes";
        "vfs objects" = "catia fruit streams_xattr";
      };
      "longhorn-backups" = {
        "path" = "/zfs/systembackups/longhorn";
        "browseable" = "no";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "longhorn";
        # Map all access to the longhorn account so pre-rotation files
        # (written via guest) and new backup blocks share one owner.
        "force user" = "longhorn";
        "force group" = "longhorn";
        "create mask" = "0644";
        "directory mask" = "0755";
      };
      "homeassistant-backups" = {
        "path" = "/zfs/systembackups/homeassistant";
        "browseable" = "no";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "homeassistant";
        "create mask" = "0644";
        "directory mask" = "0755";
      };
      # ---- Ingest shares (user-facing, also NFS-exported — oplocks disabled to prevent
      #      stale-cache races when NFS clients read files written via SMB) ----
      "ingest-ebooks" = {
        "path" = "/zfs/ingest/ebooks";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-documents" = {
        "path" = "/zfs/ingest/documents";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-3dmodels" = {
        "path" = "/zfs/ingest/3dmodels";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-games" = {
        "path" = "/zfs/ingest/games";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-movies" = {
        "path" = "/zfs/ingest/movies";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-tvshows" = {
        "path" = "/zfs/ingest/tvshows";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      "ingest-music" = {
        "path" = "/zfs/ingest/music";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
      # ---- Scanner shares (per-share SMB2_02 override for HP M281 compatibility) ----
      "scans" = {
        "path" = "/zfs/scan/scans";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444 samantha rowan greyson scanner";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
      "scans-paperless" = {
        # Points to the same path as ingest-documents — files dropped here are
        # immediately visible as Paperless-ngx consume folder input.
        "path" = "/zfs/ingest/documents";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "scanner xrs444 samantha rowan greyson";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
      # ---- 3D print library: opened from Bambu Studio on xlt1-t / xdt1-t.
      "3dprints" = {
        "path" = "/zfs/documents/3dprints";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444";
        "force user" = "xrs444";
        "create mask" = "0644";
        "directory mask" = "0755";
        # Keep macOS metadata in xattrs; "._" files would show up as junk models.
        "vfs objects" = "catia fruit streams_xattr";
        "fruit:metadata" = "stream";
        "veto files" = "/._*/.DS_Store/";
        "delete veto files" = "yes";
      };
      # ---- Distribution share: arbitrary files (fonts, etc.) kept out of git.
      #      Writable here over SMB for xrs444 only; exported read-only over NFS
      #      (see exports above) so consuming hosts can't accidentally modify it.
      "distribute" = {
        "path" = "/zfs/distribute";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "xrs444";
        "create mask" = "0644";
        "directory mask" = "0755";
        "oplocks" = "no";
        "level2 oplocks" = "no";
      };
    };
  };

  services.samba-wsdd = {
    enable = true;
    openFirewall = true;
  };

}

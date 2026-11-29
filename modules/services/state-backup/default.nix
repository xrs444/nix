# Summary: Daily rsync of non-rebuildable host state (Kanidm backups, ACME, SSH host keys, runner/Samba state) onto the ZFS systembackups dataset, enabled via the "state-backup" hostRole.
#
# Why rsync and not borg: /zfs/systembackups is already sanoid-snapshotted and
# syncoid-replicated to xsvr2 (and offsite from there), so a plain mirror gets
# history, replication and offsite copies for free. Paths per host are set with
# services.stateBackup.paths in that host's config.
#
# Added 2026-11-27 after xsvr1's root mdraid (2x BX500) was found to have a
# faulty member: root holds state that cannot be rebuilt from the flake.
{
  hostname,
  hostRoles ? [ ],
  lib,
  config,
  pkgs,
  ...
}:
let
  hasRole = lib.elem "state-backup" hostRoles;
in
{
  options.services.stateBackup = {
    paths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Absolute paths to mirror. Missing paths are skipped with a warning.";
    };

    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/zfs/systembackups";
      description = "Dataset mountpoint that must be mounted before the job writes; the job refuses to run otherwise so it can never fill the root filesystem.";
    };

    destination = lib.mkOption {
      type = lib.types.str;
      default = "/zfs/systembackups/${hostname}-state";
      description = "Directory the paths are mirrored into (original paths are recreated beneath it).";
    };

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 03:30:00";
      description = "OnCalendar time. Default runs after Kanidm's 02:00 online backup and before the :15 syncoid pass.";
    };
  };

  config = lib.mkIf hasRole (
    let
      cfg = config.services.stateBackup;
      script = pkgs.writeShellScript "state-backup" ''
        set -u
        if ! ${pkgs.util-linux}/bin/mountpoint -q ${lib.escapeShellArg cfg.mountPoint}; then
          echo "state-backup: ${cfg.mountPoint} is not mounted, refusing to write" >&2
          exit 1
        fi
        mkdir -p ${lib.escapeShellArg cfg.destination}
        rc=0
        for p in ${lib.escapeShellArgs cfg.paths}; do
          if [ ! -e "$p" ]; then
            echo "state-backup: $p does not exist, skipping" >&2
            continue
          fi
          # -R recreates the full source path under the destination; --delete keeps
          # it an exact mirror (history comes from the dataset's snapshots).
          ${pkgs.rsync}/bin/rsync -aHAXR --delete "$p" ${lib.escapeShellArg cfg.destination}/ || rc=1
        done
        exit $rc
      '';
    in
    {
      systemd.services.state-backup = {
        description = "Mirror non-rebuildable host state to ${cfg.destination}";
        after = [ "zfs-mount.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = script;
          # Keys and DBs: keep the mirror root-only.
          UMask = "0077";
          Nice = 19;
          IOSchedulingClass = "idle";
        };
      };

      systemd.timers.state-backup = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.schedule;
          Persistent = true;
          RandomizedDelaySec = "5m";
        };
      };
    }
  );
}

# Summary: Daily mirror of non-rebuildable host state onto the ZFS systembackups dataset, enabled via the "state-backup" hostRole (local copy on ZFS hosts, rsync-over-ssh push otherwise) and received on hosts with the "state-backup-target" role.
#
# Why rsync and not borg: /zfs/systembackups is already sanoid-snapshotted and
# syncoid-replicated to xsvr2 (and offsite from there), so a plain mirror gets
# history, replication and offsite copies for free. Paths per host are set with
# services.stateBackup.paths in that host's config.
#
# Local mode (default): the host has the dataset mounted and rsyncs into it.
# Remote mode (services.stateBackup.remote set): the host pushes to the target
# over ssh, authenticating with its own SSH host key. The target authorizes
# only that key, forced into `rrsync -wo <dir>/<host>` (write-only, confined
# to that host's directory), so a compromised client can't read or touch
# another host's backup. Files land owned by the receiving user; ownership is
# not preserved (restores are a manual `cp`/`chown` job).
#
# Added 2026-11-29 after xsvr1's root mdraid (2x BX500) was found to have a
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
  isClient = lib.elem "state-backup" hostRoles;
  isTarget = lib.elem "state-backup-target" hostRoles;
  cfg = config.services.stateBackup;

  # Target side layout. The dataset mountpoint must be mounted before anything
  # is written, so nothing can ever fill the root filesystem.
  recvMount = "/zfs/systembackups";
  recvBase = "${recvMount}/remote-state";
  recvUser = "statebackup";

  mountGuard = mp: ''
    if ! ${pkgs.util-linux}/bin/mountpoint -q ${lib.escapeShellArg mp}; then
      echo "state-backup: ${mp} is not mounted, refusing to write" >&2
      exit 1
    fi
  '';

  # Forced command for one client's authorized key.
  recvCommand =
    host:
    pkgs.writeShellScript "state-backup-recv-${host}" ''
      ${mountGuard recvMount}
      mkdir -p ${recvBase}/${host}
      exec ${pkgs.rrsync}/bin/rrsync -wo ${recvBase}/${host}
    '';

  knownHosts = "/var/lib/state-backup/known_hosts";
in
{
  options.services.stateBackup = {
    paths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Absolute paths to mirror. Missing paths are skipped with a warning.";
    };

    includeHostIdentity = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Also mirror the host's sops age key and SSH host keys (every NixOS host has them; the age key is its secrets-decryption identity, base-nixos.nix).";
    };

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "msg.sock"
        "winbindd_privileged"
      ];
      description = "rsync --exclude patterns (live sockets/pipes under Samba's state dir that rsync can't copy and logs noisily about).";
    };

    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/zfs/systembackups";
      description = "Local mode: dataset mountpoint that must be mounted before the job writes; the job refuses to run otherwise so it can never fill the root filesystem.";
    };

    destination = lib.mkOption {
      type = lib.types.str;
      default = "/zfs/systembackups/${hostname}-state";
      description = "Local mode: directory the paths are mirrored into (original paths are recreated beneath it).";
    };

    remote = lib.mkOption {
      default = null;
      description = "Push to a state-backup-target host over ssh instead of copying locally.";
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              description = "Target host, e.g. xsvr1.lan.";
            };
            user = lib.mkOption {
              type = lib.types.str;
              default = recvUser;
              description = "Account on the target that receives the push.";
            };
            identityFile = lib.mkOption {
              type = lib.types.str;
              default = "/etc/ssh/ssh_host_ed25519_key";
              description = "Private key used to authenticate; its public half must be listed in the target's services.stateBackup.receivers.";
            };
          };
        }
      );
    };

    receivers = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        xsvr2 = "ssh-ed25519 AAAA...";
      };
      description = "Target only: client hostname -> SSH public key allowed to push to <remote-state>/<hostname> (get it with `ssh-keyscan -t ed25519 <host>`).";
    };

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 03:30:00";
      description = "OnCalendar time. Default runs after Kanidm's 02:00 online backup and before the :15 syncoid pass.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf isClient (
      let
        identityPaths = [
          "/etc/ssh/sops-age-key.txt"
          "/etc/ssh/ssh_host_ed25519_key"
          "/etc/ssh/ssh_host_ed25519_key.pub"
          "/etc/ssh/ssh_host_rsa_key"
          "/etc/ssh/ssh_host_rsa_key.pub"
          # Hybrid PQ host key, generated by default since NixOS 26.11.
          "/etc/ssh/ssh_host_mldsa44_ed25519_key"
          "/etc/ssh/ssh_host_mldsa44_ed25519_key.pub"
        ];
        allPaths = lib.unique (cfg.paths ++ lib.optionals cfg.includeHostIdentity identityPaths);
        excludes = lib.concatMapStringsSep " " (e: "--exclude=${lib.escapeShellArg e}") cfg.exclude;

        # NB: the remote destination must be exactly "." -- rrsync 3.5 rejects "./"
        # and "/" with "unsafe arg" (verified against the real binary on xsvr1).
        rsyncOne =
          if cfg.remote == null then
            ''${pkgs.rsync}/bin/rsync -aHAXR --delete ${excludes} "$p" ${lib.escapeShellArg cfg.destination}/''
          else
            ''
              ${pkgs.rsync}/bin/rsync -rlptDR --delete ${excludes} \
                -e "${pkgs.openssh}/bin/ssh -i ${cfg.remote.identityFile} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=${knownHosts} -o ConnectTimeout=15" \
                "$p" ${cfg.remote.user}@${cfg.remote.host}:.'';
        script = pkgs.writeShellScript "state-backup" ''
          set -u
          ${
            if cfg.remote == null then
              ''
                ${mountGuard cfg.mountPoint}
                mkdir -p ${lib.escapeShellArg cfg.destination}
              ''
            else
              ""
          }
          rc=0
          for p in ${lib.escapeShellArgs allPaths}; do
            if [ ! -e "$p" ]; then
              echo "state-backup: $p does not exist, skipping" >&2
              continue
            fi
            # -R recreates the full source path under the destination; --delete keeps
            # it an exact mirror (history comes from the dataset's snapshots).
            ${rsyncOne} || rc=1
          done
          exit $rc
        '';
      in
      {
        systemd.services.state-backup = {
          description =
            if cfg.remote == null then
              "Mirror non-rebuildable host state to ${cfg.destination}"
            else
              "Push non-rebuildable host state to ${cfg.remote.host}";
          after = if cfg.remote == null then [ "zfs-mount.service" ] else [ "network-online.target" ];
          wants = lib.optional (cfg.remote != null) "network-online.target";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = script;
            # Keys and DBs: keep the mirror root-only.
            UMask = "0077";
            Nice = 19;
            IOSchedulingClass = "idle";
            StateDirectory = "state-backup";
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
    ))

    (lib.mkIf isTarget {
      users.groups.${recvUser} = { };
      users.users.${recvUser} = {
        isSystemUser = true;
        group = recvUser;
        home = "/var/empty";
        # sshd runs the forced command through the account's shell, so it can't be nologin.
        shell = "${pkgs.bash}/bin/bash";
        # "*" = no password but not locked (a locked "!" account is refused by sshd).
        hashedPassword = "*";
        openssh.authorizedKeys.keys = lib.mapAttrsToList (
          host: key: ''restrict,command="${recvCommand host}" ${key}''
        ) cfg.receivers;
      };

      # The dataset is mounted by ZFS after early boot, so create the receive
      # root from a unit ordered after zfs-mount rather than with tmpfiles.
      systemd.services.state-backup-recv-prepare = {
        description = "Prepare ${recvBase} for state-backup pushes";
        wantedBy = [ "multi-user.target" ];
        after = [ "zfs-mount.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${mountGuard recvMount}
          install -d -o ${recvUser} -g ${recvUser} -m 0700 ${recvBase}
        '';
      };
    })
  ];
}

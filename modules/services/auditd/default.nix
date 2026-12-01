# Summary: Linux audit (auditd) on every NixOS host with a small, high-signal
# rule set, forwarded to the journal so Alloy ships it to Loki.
#
# Pipeline: kernel audit -> auditd (/var/log/audit, local copy) -> audisp-syslog
# plugin -> journald -> Alloy (modules/services/monitoring/promtail.nix, and
# alloy-cmr on cmrpi1) -> Loki, where lines carry the label audit="true".
# Loki ruler alerts on the "alert:" keys below are defined in the flux repo
# (apps/observability/loki/configmap-loki-rules.yaml) and go to Alertmanager ->
# Apprise -> ntfy.
#
# Rule design constraints:
#   - Only syscalls present on both x86_64 and aarch64 (arch=b64 only; no b32
#     rules, the ARM hosts have no compat syscall table worth watching).
#   - No path watches on files that may not exist: NixOS loads the rules with
#     `auditctl -R`, and one bad line fails audit.service (and with it the
#     deploy-rs activation).
#   - No blanket execve logging: builders (xsvr1) and the KVM/Talos hosts
#     would flood Loki. Exec/priv rules are scoped to interactive sessions
#     (auid>=1000, auid set), which systemd services and nix builds never have.
#
# Keys (k=...):
#   alert: code_injection  ptrace POKE* into another process
#   alert: exec_shm        program executed from /dev/shm
#   alert: kmod_user       kernel module (un)load from an interactive session
#   log:   root_cmd        every command run as root from an interactive session
#   log:   time_change     clock changed from an interactive session
#   log:   mount_user      mount/umount from an interactive session
#   log:   sshd_config     sshd config replaced
#
# Opt out per host with `homeprod.auditd.enable = false;`.
{
  config,
  lib,
  ...
}:
let
  cfg = config.homeprod.auditd;
  interactive = "-F auid>=1000 -F auid!=unset";
in
{
  options.homeprod.auditd.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Enable auditd with the shared rule set and journal forwarding.";
  };

  config = lib.mkIf cfg.enable {
    security.auditd.enable = true;

    # Forward every audit record to syslog (journald). Records keep their
    # key="..." field, which the Loki alert rules match on.
    security.auditd.plugins.syslog.active = true;

    security.audit = {
      enable = true;
      # Never panic the kernel on audit loss; log to printk instead.
      failureMode = "printk";
      backlogLimit = 8192;
      rules = [
        # Process injection: PTRACE_POKETEXT (4), POKEDATA (5), POKEUSER (6).
        "-a always,exit -F arch=b64 -S ptrace -F a0=0x4 -k code_injection"
        "-a always,exit -F arch=b64 -S ptrace -F a0=0x5 -k code_injection"
        "-a always,exit -F arch=b64 -S ptrace -F a0=0x6 -k code_injection"

        # Payloads staged in shared memory (common fileless-malware pattern).
        "-a always,exit -F arch=b64 -S execve -F dir=/dev/shm -k exec_shm"

        # Kernel modules loaded by a person (rootkits), not kernel autoload.
        "-a always,exit -F arch=b64 -S init_module,finit_module,delete_module ${interactive} -k kmod_user"

        # Forensic trail for interactive root activity.
        "-a always,exit -F arch=b64 -S execve -F euid=0 ${interactive} -k root_cmd"
        "-a always,exit -F arch=b64 -S settimeofday,clock_settime,adjtimex ${interactive} -k time_change"
        "-a always,exit -F arch=b64 -S mount,umount2 ${interactive} -k mount_user"

        # /etc/ssh/sshd_config always exists (openssh is on every host).
        "-w /etc/ssh/sshd_config -p wa -k sshd_config"
      ];
    };
  };
}

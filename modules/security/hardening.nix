# Summary: Shared kernel/sysctl hardening baseline for every NixOS host (imported from hosts/base-nixos.nix).
#
# Scope is deliberately conservative: settings that close kernel info leaks,
# local privilege-escalation primitives and ICMP redirect/source-route MITM,
# without touching anything a role module depends on:
#
#   - ip_forward / ipv6 forwarding: owned by iprouting, keepalived, tailscale
#     and hosts/nixos-arm/common/performance.nix. Not set here.
#   - rp_filter: keepalived needs loose (2) for asymmetric VIP routing, and the
#     NixOS firewall already does reverse-path filtering. Not set here.
#   - accept_ra: xts1/xidm1 tune it per interface. Not set here.
#   - Kernel module loading: ZFS, KVM, WireGuard and friends load on demand,
#     so kernel.modules_disabled / lockKernelModules are not used.
#   - vm.mmap_rnd_bits: xpbx1 (Pi3B) pins it lower. Not set here.
#
# Every sysctl uses priority 900 (hardenPrio): above nixpkgs' own mkDefault
# (1000; e.g. config/sysctl.nix sets kernel.kptr_restrict = mkDefault 1, and
# two same-priority sysctl definitions are a hard eval error even when equal),
# but below a plain assignment (100), so a host or role module can still
# override a single key normally. Per-host switches live under homeprod.hardening.
{
  config,
  lib,
  ...
}:
let
  cfg = config.homeprod.hardening;
  hardenPrio = lib.mkOverride 900;
in
{
  options.homeprod.hardening = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Apply the shared kernel/sysctl hardening baseline.";
    };

    protectKernelImage = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set security.protectKernelImage (kexec_load_disabled=1 plus the
        `nohibernate` kernel parameter). Disable on a host that needs
        hibernation or kexec.
      '';
    };

    logMartians = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Log packets with impossible source addresses. Turn off on a routing
        host if asymmetric paths make the log noisy in Loki.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    security.protectKernelImage = lib.mkDefault cfg.protectKernelImage;

    boot.kernel.sysctl = lib.mapAttrs (_: hardenPrio) (
      {
        # --- Kernel info leaks -------------------------------------------
        # Hide kernel pointers from everyone (defeats KASLR leaks via /proc).
        "kernel.kptr_restrict" = 2;
        # Only root reads dmesg (kernel addresses, hardware details).
        "kernel.dmesg_restrict" = 1;
        # Unprivileged perf_event_open exposes kernel internals (2 = no
        # kernel profiling without CAP_PERFMON/root).
        "kernel.perf_event_paranoid" = 2;

        # --- Local privilege escalation primitives ------------------------
        # Unprivileged eBPF has been the source of many kernel LPEs.
        "kernel.unprivileged_bpf_disabled" = 1;
        # Constant blinding in the BPF JIT (JIT spraying).
        "net.core.bpf_jit_harden" = 2;
        # Processes may only ptrace their own descendants (stops a
        # compromised user process reading ssh-agent / browser memory).
        # gdb -p / strace -p on unrelated PIDs then needs sudo.
        "kernel.yama.ptrace_scope" = 1;
        # Block the classic /tmp symlink/hardlink/FIFO/regular-file races.
        "fs.protected_symlinks" = 1;
        "fs.protected_hardlinks" = 1;
        "fs.protected_fifos" = 2;
        "fs.protected_regular" = 2;
        # No core dumps from setuid binaries (they can leak secrets).
        "fs.suid_dumpable" = 0;

        # --- Network: redirects and source routing ------------------------
        # ICMP redirects let anyone on the segment rewrite routes (MITM).
        # Set on both `all` and `default` so new interfaces (bonds, VLANs,
        # bridges, tailscale0) inherit it.
        "net.ipv4.conf.all.accept_redirects" = 0;
        "net.ipv4.conf.default.accept_redirects" = 0;
        "net.ipv4.conf.all.secure_redirects" = 0;
        "net.ipv4.conf.default.secure_redirects" = 0;
        "net.ipv6.conf.all.accept_redirects" = 0;
        "net.ipv6.conf.default.accept_redirects" = 0;
        # Hosts should not tell peers to reroute; the Firewalla/BGP own that.
        "net.ipv4.conf.all.send_redirects" = 0;
        "net.ipv4.conf.default.send_redirects" = 0;
        # Source-routed packets let a sender pick the path through us.
        "net.ipv4.conf.all.accept_source_route" = 0;
        "net.ipv4.conf.default.accept_source_route" = 0;
        "net.ipv6.conf.all.accept_source_route" = 0;
        "net.ipv6.conf.default.accept_source_route" = 0;

        # --- Network: misc -----------------------------------------------
        "net.ipv4.tcp_syncookies" = 1;
        "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
        "net.ipv4.icmp_ignore_bogus_error_responses" = 1;
        # RFC 1337: drop RSTs for sockets in TIME_WAIT (TIME_WAIT assassination).
        "net.ipv4.tcp_rfc1337" = 1;
      }
      // lib.optionalAttrs cfg.logMartians {
        "net.ipv4.conf.all.log_martians" = 1;
        "net.ipv4.conf.default.log_martians" = 1;
      }
    );
  };
}

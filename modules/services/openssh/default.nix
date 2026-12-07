# Summary: NixOS module for OpenSSH, enables SSH service, fail2ban (with an
# Apprise/ntfy ban-notification action), and configures firewall settings.
{ pkgs, ... }:
{
  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PasswordAuthentication = false;
      # Defaults to true, which leaves a PAM password path open over SSH even
      # with PasswordAuthentication off. Keys only.
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # Custom fail2ban action: POST an alert to Apprise (-> ntfy, tag "alerts" ->
  # xrs444's topic) whenever a jail bans an IP. actionunban is intentionally
  # empty — we only alert on lockout, not release. Absolute curl path because
  # fail2ban's systemd unit runs with a restricted PATH.
  environment.etc."fail2ban/action.d/apprise-ntfy.local".text = ''
    [Definition]
    actionstart =
    actionstop =
    actioncheck =
    actionunban =
    actionban = ${pkgs.curl}/bin/curl -f --http1.1 --max-time 10 -X POST https://apprise.xrs444.net/notify/apprise -H "Content-Type: application/json" -d '{"title":"fail2ban: <ip> banned on <fq-hostname>","body":"Jail <name> banned <ip> after <failures> failures (bantime <bantime>s).","type":"warning","tag":"alerts"}'
  '';

  services.fail2ban = {
    enable = true;
    maxretry = 5;
    # Short initial ban (10m) so a client offering several SSH-agent keys in one
    # connection attempt (each rejected key = one failed-auth log line) doesn't
    # lock itself out for an hour. bantime-increment still escalates for anyone
    # actually hammering the server (repeat bans within maxtime climb 10m -> ... -> 168h).
    bantime = "10m";
    # Fleet-wide exemptions (previously copy-pasted per host):
    #   172.20.3.0/24 — Talos nodes; Termix pods SSH in from here and were tripping
    #                   the sshd jail on xsvr1-4.
    #   172.20.1.10   — deploy hub (CI/deploy-rs source); bans of it left hosts stuck
    #                   on old generations (xts1/xidm1, bug-510/524/527).
    # Matters more from fail2ban 1.1.1 on: its sshd filter now also matches OpenSSH's
    # `sshd-session` log lines, so it counts failures it used to miss.
    ignoreIP = [
      "172.20.3.0/24"
      "172.20.1.10"
    ];
    bantime-increment = {
      enable = true;
      multipliers = "1 2 4 8 16 32 64";
      maxtime = "168h";
    };
    jails.sshd.settings = {
      enabled = true;
      filter = "sshd";
      maxretry = 10;
      # Keep the default ban action (iptables-multiport: the fleet uses the iptables
      # firewall, networking.nftables.enable is off) and append the Apprise notification.
      # NixOS's ini generator drops this string in verbatim with no
      # auto-indentation, so the continuation line must be manually indented —
      # fail2ban's INI parser (Python configparser) treats an unindented
      # second line as a bare, keyless line and rejects the whole file.
      action = "%(action_)s\n           apprise-ntfy";
    };
  };

}

# Summary: SFTP-only access for Omada controller backups on xsvr1 (replaced the cleartext vsftpd service).
{ pkgs, config, ... }:
{
  # Sops secret for the omada-ftp account password (hash). The account name predates the move
  # from FTP to SFTP; it is kept so the controller's stored credentials keep working.
  sops.secrets."omada-ftp-password" = {
    sopsFile = ../../../secrets/omada-ftp.yaml;
    key = "hashed_password";
    neededForUsers = true;
    mode = "0400";
    owner = "root";
    group = "root";
  };

  # Backup account: no shell, SFTP only (see the sshd Match block below).
  users.users.omada-ftp = {
    isSystemUser = true;
    group = "omada-ftp";
    home = "/zfs/systembackups/omada";
    createHome = true;
    shell = "${pkgs.shadow}/bin/nologin";
    hashedPasswordFile = config.sops.secrets."omada-ftp-password".path;
  };
  users.groups.omada-ftp = { };

  # Workaround: ensure the password hash is set in the shadow file.
  system.activationScripts.omada-ftp-password = {
    text = ''
      # Read the password hash from sops secret
      if [ -f "${config.sops.secrets."omada-ftp-password".path}" ]; then
        HASH=$(cat "${config.sops.secrets."omada-ftp-password".path}")
        ${pkgs.shadow}/bin/usermod -p "$HASH" omada-ftp || true
      fi
    '';
    deps = [ "users" ];
  };

  # sshd requires a chroot root that is root-owned and not group/other-writable, so the
  # writable upload dir is a subdirectory: Omada's SFTP "path" is /backups.
  # (Old FTP-era backups remain in /zfs/systembackups/omada; nothing writes there any more.)
  systemd.tmpfiles.rules = [
    "d /zfs/systembackups 0755 root root -"
    "d /zfs/systembackups/omada-sftp 0755 root root -"
    "d /zfs/systembackups/omada-sftp/backups 0755 omada-ftp omada-ftp -"
  ];

  # Password auth is off globally (modules/services/openssh); it is enabled only for this
  # account and only from the Talos node subnet (Omada's pod is masqueraded to a node IP).
  # No shell, no forwarding, confined to the chroot. Omada must connect to xsvr1's IPv4
  # address (172.20.3.201): an IPv6 connection would not match the Address restriction.
  services.openssh.extraConfig = ''
    Match User omada-ftp Address 172.20.3.0/24
      PasswordAuthentication yes
      ChrootDirectory /zfs/systembackups/omada-sftp
      ForceCommand internal-sftp -d /backups
      AllowTcpForwarding no
      X11Forwarding no
      PermitTTY no
      PermitTunnel no
  '';
}

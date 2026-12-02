# Omada SFTP backups

SFTP-only backup target for the Omada controller (replaced the cleartext vsftpd service, 2026-12).

## xsvr1

- **Account:** `omada-ftp` (name kept from the FTP era so the controller's stored credentials
  keep working). Password hash comes from sops (`secrets/omada-ftp.yaml`).
- **Access:** sshd `Match User omada-ftp Address 172.20.3.0/24` — password auth enabled for this
  user only, SFTP only (`internal-sftp`), no shell/forwarding, chrooted to
  `/zfs/systembackups/omada-sftp`. Upload directory is `/backups`.
- **Controller settings:** SFTP, server `172.20.3.201` (IPv4 — an IPv6 connection won't match the
  source restriction), port 22, path `/backups`.
- **Old backups** from the FTP era remain in `/zfs/systembackups/omada` (root-readable only by
  the account); nothing writes there any more.

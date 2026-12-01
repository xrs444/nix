# Nixible configuration for cmrnas (Synology DS923+ at the CMR site, DSM 7.4)
#
# Scope today (deliberately small and additive): the node_exporter container that
# the CMR Alloy collector scrapes for NAS host metrics, including mdadm RAID state
# (node_md_*), filesystem usage and load. The existing containers (Omada 6 controller,
# AdGuard, Immich) are NOT managed here yet: adopt them one at a time with
# `--check --diff` once their compose files are mirrored (see docs/cmr-site-recon.md).
#
# DSM is not a general-purpose Linux box and has no python3 by default, so every task
# uses the interpreter-free `raw` module (shell on the target). Docker lives at
# /usr/local/bin/docker (Container Manager) and its socket is root-only, so tasks run
# with `become` (sudo). DSM sudo asks for the user's password:
#
#   nix run .#cmrnas -- --ask-become-pass
#
# Prerequisites (one-time, in DSM, by the user):
#   - SSH enabled (Control Panel > Terminal & SNMP) and an administrators-group account
#     to connect as (set `ansible_user` below), with ~/.ssh/thomas-local_key's public key
#     in that account's ~/.ssh/authorized_keys (`ssh-copy-id` works; DSM needs the home
#     directory and ~/.ssh to be mode 700/755 and authorized_keys 600).
#
# Layout follows the other Container Manager projects: /volume1/docker/<name>/compose.yaml.
{ pkgs, ... }:
let
  common = import ../common/default.nix { inherit pkgs; };

  composeDir = "/volume1/docker/node-exporter";

  # Bound to the LAN address only (the NAS has a DHCP reservation at 192.168.0.11).
  # host network + pid host so the exporter sees the real host; no bridge network is
  # created (Docker's default pools overlap the home 172.16.0.0/12 ranges, which must
  # stay reachable through the IPsec tunnel).
  composeFile = ''
    services:
      node-exporter:
        image: quay.io/prometheus/node-exporter:v1.9.1
        container_name: node-exporter
        restart: unless-stopped
        network_mode: host
        pid: host
        command:
          - --path.rootfs=/host
          - --web.listen-address=192.168.0.11:9100
        # No ":rslave" propagation flag: DSM's / is a private mount, so Docker refuses
        # to start the container ("path / is mounted on / but it is not a shared or
        # slave mount"). The default recursive bind still exposes /volume1 etc.
        volumes:
          - /:/host:ro

    networks:
      default:
        name: host
        external: true
  '';
in
{
  collections = common.collections // { };

  inventory = {
    all = {
      hosts = {
        cmrnas = {
          # Reached directly over the CMR LAN (IPsec tunnel from home).
          ansible_host = "192.168.0.11";
          ansible_connection = "ssh";
          # An administrators-group DSM account the user has set up for SSH key login.
          ansible_user = "thomas-local";
        };
      };
      vars = common.vars // {
        # No python on DSM: use raw/shell only, and ask for the sudo password at run time.
        ansible_become = true;
        ansible_become_method = "sudo";
      };
    };
  };

  playbook = [
    {
      name = "CMR NAS node_exporter";
      hosts = "cmrnas";
      gather_facts = false;
      become = true;

      tasks = [
        {
          name = "Verify connectivity and Docker";
          raw = "/usr/local/bin/docker --version";
          changed_when = false;
        }
        {
          name = "Create the node-exporter project directory";
          raw = "mkdir -p ${composeDir}";
          changed_when = false;
        }
        {
          # Writes the compose file only when it differs (so a re-run reports no change).
          name = "Install the node-exporter compose file";
          raw = ''
            cat > ${composeDir}/compose.yaml.new <<'COMPOSE_EOF'
            ${composeFile}COMPOSE_EOF
            if cmp -s ${composeDir}/compose.yaml.new ${composeDir}/compose.yaml; then
              rm -f ${composeDir}/compose.yaml.new; echo UNCHANGED
            else
              mv ${composeDir}/compose.yaml.new ${composeDir}/compose.yaml; echo CHANGED
            fi
          '';
          register = "compose_result";
          changed_when = "'CHANGED' in compose_result.stdout";
        }
        {
          name = "Start node-exporter";
          raw = "cd ${composeDir} && /usr/local/bin/docker compose up -d";
          register = "up_result";
          changed_when = "('Started' in up_result.stdout + up_result.stderr) or ('Recreated' in up_result.stdout + up_result.stderr) or ('Created' in up_result.stdout + up_result.stderr)";
        }
        {
          name = "Check the exporter answers on the LAN address";
          raw = "/usr/local/bin/docker exec node-exporter wget -q -O - http://192.168.0.11:9100/metrics 2>/dev/null | head -c 200 || true";
          changed_when = false;
        }
      ];
    }
  ];
}

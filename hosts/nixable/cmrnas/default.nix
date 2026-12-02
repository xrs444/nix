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
#   - SSH enabled (Control Panel > Terminal & SNMP); the "ansible" DSM account (already
#     in the administrators group) with the public half of its own key,
#     ~/.ssh/ansible_key.pub (create it with
#     `ssh-keygen -t ed25519 -f ~/.ssh/ansible_key -C "ansible (nixible)"`), in
#     /var/services/homes/ansible/.ssh/authorized_keys. DSM ignores the key unless the
#     home directory is not group/world-writable (755), ~/.ssh is 700 and
#     authorized_keys is 600, all owned by ansible.
#   - The "ansible" account's DSM password for sudo (`--ask-become-pass`), unless a
#     NOPASSWD drop-in is added under /etc/sudoers.d (DSM updates can reset it).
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
  # NOTE: this text is passed to Ansible's `raw` module, which splits its arguments with
  # shell-style quoting. Do not put apostrophes or unbalanced quotes inside it (including
  # in YAML comments), or the playbook fails to parse. The rootfs mount has no :rslave
  # propagation flag on purpose: the DSM root is a private mount, so Docker refuses to
  # start the container with it; the default recursive bind still exposes /volume1.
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
          # The existing "ansible" DSM account (uid 1034, administrators group, home
          # /var/services/homes/ansible), same user every other nixable host uses.
          # It authenticates with its OWN key pair (~/.ssh/ansible_key), not the
          # thomas-local key that the other nixable hosts still borrow (common/default.nix):
          # keys are not shared between users. `just deploy-ssh-key` is NOT used for DSM:
          # it creates users with useradd and writes under /home, neither of which fits DSM.
          ansible_user = "ansible";
          ansible_private_key_file = "~/.ssh/ansible_key";
          # Offer only that key (not whatever else the agent holds).
          ansible_ssh_common_args = "-o IdentitiesOnly=yes";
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

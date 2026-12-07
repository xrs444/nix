# Summary: NixOS module for Let's Encrypt, manages certificate issuance and renewal for multiple hosts.
{
  config,
  hostRoles ? [ ],
  lib,
  pkgs,
  ...
}:

let
  domain = "xrs444.net";

  # Role-based configuration from flake.nix host definitions
  isPrimaryServer = lib.elem "letsencrypt-primary" hostRoles;
  isLetsencryptHost = lib.elem "letsencrypt-host" hostRoles || isPrimaryServer;
  isKanidmServer =
    lib.elem "kanidm-server" hostRoles
    || lib.elem "kanidm-primary" hostRoles
    || lib.elem "kanidm-replica" hostRoles;
  hasReverseProxy = lib.elem "reverse-proxy" hostRoles;

  # Generate certificates for all letsencrypt hosts
  allHosts = [
    "xsvr1"
    "xsvr2"
    "xsvr3"
    "xcomm1"
    "xts1"
    "xidm1"
    "xpbx1"
  ];
  # Provide a default for minimalImage if not defined
  minimalImage = if config ? minimalImage then config.minimalImage else false;
in

lib.mkIf (!minimalImage) {
  # SOPS secrets for Cloudflare (only on primary) and acme SSH key (all hosts)
  sops.secrets = lib.mkMerge [
    (lib.mkIf isPrimaryServer {
      cloudflare_dns_api_token = {
        sopsFile = ../../../secrets/cloudflare.yaml;
        key = "dns_api_token";
        owner = "acme";
        group = "acme";
        mode = "0400";
      };
      # Private key used to rsync certs to remote letsencrypt-host nodes after renewal
      acme_ssh_private_key = {
        sopsFile = ../../../secrets/acme.yaml;
        key = "ssh-private-key";
        owner = "acme";
        group = "acme";
        mode = "0400";
      };
    })
    (lib.mkIf isLetsencryptHost {
      acme_ssh_key = {
        sopsFile = ../../../secrets/acme.yaml;
        key = "ssh-key";
        owner = "root";
        group = "root";
        mode = "0400";
      };
    })
  ];

  # ACME config: xsvr1 generates all host certs + idm.xrs444.net
  security.acme = lib.mkIf isPrimaryServer {
    acceptTerms = true;
    defaults = {
      email = "admin@${domain}";
      dnsProvider = "cloudflare";
      dnsResolver = "1.1.1.1:53";
      environmentFile = pkgs.writeText "cloudflare-creds" ''
        CLOUDFLARE_DNS_API_TOKEN_FILE=${config.sops.secrets.cloudflare_dns_api_token.path}
        CLOUDFLARE_PROPAGATION_TIMEOUT=300
        CLOUDFLARE_POLLING_INTERVAL=15
        CLOUDFLARE_TTL=120
      '';
      # lego 5 (NixOS 26.11): the old extraLegoFlags "--dns.disable-cp" (lego v4)
      # is rejected outright, and "--dns.resolvers" duplicated dnsResolver above.
      # Skip the authoritative-NS propagation check (was --dns.disable-cp); the
      # recursive check is off by default. Together: same behaviour as before.
      dnsAuthoritativePropagationCheck = false;
      dnsRecursivePropagationCheck = false;
    };
    certs = lib.mkMerge (
      # Host certificates
      (map (h: {
        "${h}.${domain}" = {
          extraDomainNames = [ ];
        };
      }) allHosts)
      ++
        # Push xpbx1 cert to xpbx1 after renewal so nginx can serve phone configs over HTTPS
        [
          {
            "xpbx1.${domain}" = {
              postRun = ''
                set -e
                SSH="${pkgs.openssh}/bin/ssh -i ${config.sops.secrets.acme_ssh_private_key.path} -o StrictHostKeyChecking=accept-new -o BatchMode=yes"
                # chmod 750 on the home dir itself — createHome sets it 700 which blocks nginx
                $SSH acme@xpbx1.lan "chmod 750 /var/lib/acme && mkdir -p /var/lib/acme/xpbx1.${domain} && chmod 750 /var/lib/acme/xpbx1.${domain}"
                ${pkgs.rsync}/bin/rsync \
                  -rl \
                  -e "$SSH" \
                  --perms --chmod=F640 \
                  /var/lib/acme/xpbx1.${domain}/ \
                  acme@xpbx1.lan:/var/lib/acme/xpbx1.${domain}/
                # cert/chain/fullchain are public — world-readable so nginx can read them
                # without requiring group membership. key.pem stays 640 (acme-only).
                $SSH acme@xpbx1.lan \
                  "chmod 644 /var/lib/acme/xpbx1.${domain}/cert.pem \
                              /var/lib/acme/xpbx1.${domain}/chain.pem \
                              /var/lib/acme/xpbx1.${domain}/fullchain.pem"
              '';
            };
          }
        ]
      ++
        # Kanidm shared certificate — generated on xsvr1, rsync'd to xsvr2/xsvr3
        # replicas so kanidm can read it at /var/lib/acme/idm.${domain}/.
        # dir: 750 (acme group traversable), key.pem: 640 (acme group),
        # cert.pem / fullchain.pem: 644 (world-readable — kanidm reads this too).
        (lib.optional isKanidmServer {
          "idm.${domain}" = {
            extraDomainNames = [
              "xsvr1.${domain}"
              "xsvr2.${domain}"
              "xidm1.${domain}"
            ];
            postRun = ''
              set -e
              SSH="${pkgs.openssh}/bin/ssh -i ${config.sops.secrets.acme_ssh_private_key.path} -o StrictHostKeyChecking=accept-new -o BatchMode=yes"
              for host in xsvr2.lan xsvr3.lan xidm1.lan; do
                $SSH acme@$host "chmod 750 /var/lib/acme && mkdir -p /var/lib/acme/idm.${domain} && chmod 750 /var/lib/acme/idm.${domain}"
                ${pkgs.rsync}/bin/rsync \
                  -rl \
                  -e "$SSH" \
                  --perms --chmod=F640 \
                  /var/lib/acme/idm.${domain}/ \
                  acme@$host:/var/lib/acme/idm.${domain}/
                $SSH acme@$host \
                  "chmod 644 /var/lib/acme/idm.${domain}/cert.pem \
                              /var/lib/acme/idm.${domain}/fullchain.pem \
                              /var/lib/acme/idm.${domain}/chain.pem"
              done
            '';
          };
        })
      ++
        # Reverse proxy service certificates
        (lib.optional hasReverseProxy {
          "prometheus.${domain}" = {
            extraDomainNames = [
              "alertmanager.${domain}"
              "grafana.${domain}"
              "auth.${domain}"
            ];
          };
        })
    );
  };

  # Pin xpbx1's host key so the postRun cert push above fails loudly (via `set -e` +
  # StrictHostKeyChecking) instead of silently accepting whatever key is live and then
  # silently going stale after a reinstall/SD-card swap — bug-499, nginx down 2026-07-20
  # to 2026-08-05 because the push kept "succeeding" while never actually reaching xpbx1.
  # xsvr2/xsvr3 (the idm.${domain} push targets above) are already covered by
  # nix/modules/services/remotebuilds/default.nix.
  # Refresh with: ssh-keyscan -t ed25519 xpbx1.lan
  programs.ssh.knownHosts = lib.mkIf isPrimaryServer {
    "xpbx1.lan" = {
      hostNames = [ "xpbx1.lan" "xpbx1" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKU5QhMkhCUP+JtK213THNUByJDMKPta6bLiEA4zDMsU";
    };
  };

  # Ensure acme user/group exists only on letsencrypt hosts
  users.users.acme = lib.mkIf isLetsencryptHost {
    isSystemUser = true;
    group = "acme";
    home = "/var/lib/acme";
    createHome = true;
    # NixOS resets the home dir to this mode on every activation, overwriting any
    # runtime chmod. Without this it defaults to 0700, which locks kanidm (in the
    # acme supplementary group) out of the synced idm.xrs444.net cert after any
    # deploy, until the next reboot re-runs acme-ssh-setup's chmod.
    homeMode = lib.mkForce "0750";
    # bash shell required for SSH-based cert delivery from xsvr1
    shell = pkgs.bash;
    # Explicitly set empty authorized keys to prevent NixOS from building them at build time
    openssh.authorizedKeys.keys = [ ];
  };

  users.groups.acme = lib.mkIf isLetsencryptHost { };

  # Set up SSH authorized keys at boot time when secrets are available
  systemd.services.acme-ssh-setup = lib.mkIf isLetsencryptHost {
    description = "Set up ACME user SSH authorized keys";
    wantedBy = [ "multi-user.target" ];
    after = [ "sops-nix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      mkdir -p /var/lib/acme/.ssh
      cat ${config.sops.secrets.acme_ssh_key.path} > /var/lib/acme/.ssh/authorized_keys
      chown -R acme:acme /var/lib/acme/.ssh
      chmod 700 /var/lib/acme/.ssh
      chmod 600 /var/lib/acme/.ssh/authorized_keys
      # createHome sets /var/lib/acme to 700; widen to 750 so nginx (acme group) can traverse it
      chmod 750 /var/lib/acme
    '';
  };

}

# Summary: Grafana Alloy collector for the CMR site; pushes metrics and logs home over the ER605<->Firewalla IPsec tunnel
#
# Role "alloy-cmr" (host cmrpi1). Replaces the pull-based monitoring-client role
# for this site: the CMR LAN is only reachable from home over IPsec, so the Pi
# scrapes locally and pushes to home:
#   metrics -> https://prometheus.xrs444.net/api/v1/write  (basic auth)
#   logs    -> https://loki.xrs444.net/cmr/loki/api/v1/push (basic auth; the path
#              is rewritten by Traefik, the plain /loki/api/v1/push stays open for
#              the NixOS promtail hosts)
# Receivers and credentials are defined in the flux repo
# (apps/observability/monitoring/ingressroute-cmr-write.yaml and
# apps/observability/loki/ingressroute-loki-cmr.yaml). The credential is
# secrets/cmr.yaml (sops), delivered to Alloy as a systemd credential so the
# DynamicUser service never needs read access to the sops path.
#
# Alloy labels its own series integrations/self, integrations/unix and
# integrations/blackbox/<target>, which overrides the scrape job_name; the CMR
# alert rules in flux match those labels.
{
  config,
  hostRoles ? [ ],
  hostname,
  lib,
  ...
}:
let
  hasRole = lib.elem "alloy-cmr" hostRoles;

  credentialName = "cmr_write_password";
  credentialPath = "/run/credentials/alloy.service/${credentialName}";

  # SNMP exporter config (auth + if_mib module), rendered by sops-nix so the community
  # string never lands in the Nix store, then handed to Alloy as a systemd credential.
  snmpCredentialName = "snmp.yml";
  snmpConfigPath = "/run/credentials/alloy.service/${snmpCredentialName}";

  # Omada devices polled over SNMP v2c (site-wide community, set in the Omada site
  # settings). Interface state/traffic only; CPU/memory are not exposed over SNMP here.
  snmpTargets = {
    cmrfw = "192.168.0.1";
    cmrswcore = "192.168.0.2";
    cmrwap = "192.168.0.3";
  };

  # CMR devices probed with ICMP from the Pi (addresses from the Omada site).
  pingTargets = {
    cmrfw = "192.168.0.1";
    cmrswcore = "192.168.0.2";
    cmrwap = "192.168.0.3";
    cmrkvm1 = "192.168.0.8";
    cmrnas = "192.168.0.11";
  };

  alloyConfig = ''
    logging {
      level = "info"
    }

    // ---- destinations (home, over the IPsec tunnel) ----
    prometheus.remote_write "home" {
      endpoint {
        url = "https://prometheus.xrs444.net/api/v1/write"
        basic_auth {
          username      = "cmr"
          password_file = "${credentialPath}"
        }
        queue_config {
          max_samples_per_send = 2000
          batch_send_deadline  = "30s"
        }
      }
      external_labels = { site = "cmr" }
    }

    loki.write "home" {
      endpoint {
        url = "https://loki.xrs444.net/cmr/loki/api/v1/push"
        basic_auth {
          username      = "cmr"
          password_file = "${credentialPath}"
        }
      }
      external_labels = { site = "cmr" }
    }

    // ---- metrics ----
    prometheus.exporter.self "alloy" {}

    prometheus.scrape "alloy" {
      targets    = prometheus.exporter.self.alloy.targets
      job_name   = "alloy-cmr"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    // fail2ban_exporter on loopback (see services.prometheus.exporters.fail2ban below)
    prometheus.scrape "fail2ban" {
      targets    = [{"__address__" = "127.0.0.1:9191"}]
      job_name   = "fail2ban"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    prometheus.exporter.unix "host" {}

    prometheus.scrape "node" {
      targets    = prometheus.exporter.unix.host.targets
      job_name   = "node"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    // ICMP reachability of the CMR devices, probed from the Pi
    prometheus.exporter.blackbox "cmr" {
      config = "{ modules: { icmp: { prober: icmp, timeout: 5s } } }"
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: address: ''
        target {
          name    = "${name}"
          address = "${address}"
          module  = "icmp"
        }
      '') pingTargets
    )}
    }

    prometheus.scrape "blackbox" {
      targets    = prometheus.exporter.blackbox.cmr.targets
      job_name   = "cmr-blackbox"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    // NAS host metrics: node_exporter container on cmrnas (hosts/nixable/cmrnas),
    // including mdadm RAID state (node_md_*), filesystem usage and load.
    prometheus.scrape "nas" {
      targets = [
        { "__address__" = "192.168.0.11:9100", "instance" = "cmrnas" },
      ]
      job_name   = "cmrnas-node"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    // Interface state/traffic of the ER605, switch and AP over SNMP v2c
    prometheus.exporter.snmp "cmr" {
      config_file = "${snmpConfigPath}"
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: address: ''
        target "${name}" {
          address = "${address}"
          module  = "if_mib"
          auth    = "cmr_v2c"
        }
      '') snmpTargets
    )}
    }

    prometheus.scrape "snmp" {
      targets    = prometheus.exporter.snmp.cmr.targets
      job_name   = "cmr-snmp"
      forward_to = [prometheus.remote_write.home.receiver]
    }

    // ---- logs ----
    loki.relabel "journal" {
      forward_to = []
      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }
      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }
      rule {
        // Audit records (modules/services/auditd): via the audisp-syslog plugin,
        // or straight from the kernel if journald's audit socket is active.
        // Lets Loki alert rules select them cheaply with {audit="true"}.
        source_labels = ["__journal_syslog_identifier"]
        regex         = "audisp-syslog|audispd"
        target_label  = "audit"
        replacement   = "true"
      }
      rule {
        source_labels = ["__journal__transport"]
        regex         = "audit"
        target_label  = "audit"
        replacement   = "true"
      }
    }

    loki.source.journal "host" {
      max_age       = "12h"
      relabel_rules = loki.relabel.journal.rules
      labels        = { host = "${hostname}", job = "journal" }
      forward_to    = [loki.write.home.receiver]
    }
  '';
in
lib.mkIf hasRole {
  sops.secrets."${credentialName}" = {
    sopsFile = ../../../secrets/cmr.yaml;
    key = "cmr_write_password";
    mode = "0400";
  };

  # SNMP v2c community of the Omada site (Omada: Settings > Site > Service > SNMP).
  # Add `cmr_snmp_community` to secrets/cmr.yaml with `sops secrets/cmr.yaml`.
  sops.secrets.cmr_snmp_community = {
    sopsFile = ../../../secrets/cmr.yaml;
    key = "cmr_snmp_community";
    mode = "0400";
  };

  sops.templates."alloy-cmr-snmp.yml" = {
    mode = "0400";
    content = ''
      auths:
        cmr_v2c:
          community: ${config.sops.placeholder.cmr_snmp_community}
          version: 2
    '' + builtins.readFile ./snmp-modules.yaml;
  };

  services.alloy = {
    enable = true;
    # Local-only status/UI listener; nothing is exposed on the LAN.
    extraFlags = [ "--server.http.listen-addr=127.0.0.1:12345" ];
  };

  environment.etc."alloy/config.alloy".text = alloyConfig;

  # cmrpi1 has no monitoring-client role, so modules/services/monitoring/exporters.nix
  # doesn't run here: expose the fail2ban exporter on loopback only and let Alloy
  # scrape it and push home with the rest of the CMR metrics.
  services.prometheus.exporters.fail2ban = lib.mkIf config.services.fail2ban.enable {
    enable = true;
    port = 9191;
    host = "127.0.0.1";
  };

  systemd.services.alloy = {
    # Needs the tunnel and DNS to push; Alloy buffers in its WAL while they are down.
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      # Read the journal for loki.source.journal.
      SupplementaryGroups = [ "systemd-journal" ];
      # Delivered as /run/credentials/alloy.service/cmr_write_password.
      LoadCredential = [
        "${credentialName}:${config.sops.secrets."${credentialName}".path}"
        "${snmpCredentialName}:${config.sops.templates."alloy-cmr-snmp.yml".path}"
      ];
    };
  };

  # Unprivileged ICMP (datagram sockets) for the blackbox prober.
  boot.kernel.sysctl."net.ipv4.ping_group_range" = "0 2147483647";
}

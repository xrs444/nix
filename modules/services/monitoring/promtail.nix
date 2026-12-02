# Log forwarding to Loki via Grafana Alloy (replaces promtail, removed in 26.05)
{
  hostname,
  hostRoles ? [ ],
  lib,
  pkgs,
  ...
}:
let
  isMonitoringServer = lib.elem "monitoring-server" hostRoles;
  isMonitoringClient = lib.elem "monitoring-client" hostRoles;
  enableAlloy = isMonitoringServer || isMonitoringClient;

  lokiUrl = "https://loki.xrs444.net/loki/api/v1/push";

  # Push authentication (Loki's /loki/api/v1/push is gated by a Traefik basicAuth middleware).
  # Enabled automatically once secrets/loki-push.yaml (key: password) exists, so this module can
  # land before the credential is created. cmrpi1 is excluded: it is not a sops recipient (see
  # .sops.yaml), so giving it a sops secret would make its activation fail.
  lokiPushSecretFile = ../../../secrets/loki-push.yaml;
  hasLokiPushAuth = builtins.pathExists lokiPushSecretFile && hostname != "cmrpi1";
  # LoadCredential below exposes the sops secret to Alloy's (dynamic) user at this path.
  lokiPushPasswordFile = "/run/credentials/alloy.service/loki_push_password";

  alloyConfig = pkgs.writeText "alloy-config.alloy" ''
        loki.source.journal "journal" {
          // relabel_rules (not a relabel component in the forward_to chain) is what
          // applies loki.relabel below: loki.source.journal strips __journal_*
          // labels before forwarding, so a downstream relabel never sees them.
          forward_to    = [loki.write.default.receiver]
          relabel_rules = loki.relabel.journal.rules
          max_age       = "12h"
          labels        = {
            host = "${hostname}",
            job  = "systemd-journal",
          }
        }

        loki.relabel "journal" {
          forward_to = []
          rule {
            source_labels = ["__journal__systemd_unit"]
            target_label  = "unit"
          }
          rule {
            source_labels = ["__journal__transport"]
            target_label  = "transport"
          }
          rule {
            source_labels = ["__journal_syslog_identifier"]
            target_label  = "syslog_identifier"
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

        loki.write "default" {
          endpoint {
            url = "${lokiUrl}"
    ${lib.optionalString hasLokiPushAuth ''
      basic_auth {
        username      = "loki-push"
        password_file = "${lokiPushPasswordFile}"
      }
    ''}      }
        }
  '';
in
{
  config = lib.mkIf enableAlloy {
    services.alloy = {
      enable = true;
      configPath = alloyConfig;
      # Alloy's default HTTP server only binds 127.0.0.1:12345 — the "keep port 9080"
      # firewall rule below was a stale assumption carried over from the old promtail
      # migration and scraped nothing fleet-wide. Bind explicitly so /metrics is
      # actually reachable on the port everyone assumes it's on.
      extraFlags = [ "--server.http.listen-addr=0.0.0.0:9080" ];
    };

    # Add journal access via service config (services.alloy creates the user/group)
    systemd.services.alloy.serviceConfig.SupplementaryGroups = [ "systemd-journal" ];

    # Loki push credential: sops secret handed to Alloy via a systemd credential, so the
    # (dynamic) alloy user needs no read access to /run/secrets.
    sops.secrets.loki_push_password = lib.mkIf hasLokiPushAuth {
      sopsFile = lokiPushSecretFile;
      key = "password";
    };
    systemd.services.alloy.serviceConfig.LoadCredential = lib.mkIf hasLokiPushAuth [
      "loki_push_password:/run/secrets/loki_push_password"
    ];

    # Keep port 9080 for Prometheus scraping (matches old promtail scrape target)
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
      9080 # alloy HTTP metrics
    ];
  };
}

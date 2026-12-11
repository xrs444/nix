# Summary: Enables fwupd (Linux Vendor Firmware Service client) so firmware
# updates can be checked/applied via `fwupdmgr` on every NixOS host, plus a
# daily check that notifies xrs444 via Apprise -> ntfy (tag "alerts", same
# route as the fail2ban action in ../openssh) when updates are available.
#
# Updates are never applied automatically; run `fwupdmgr update` by hand.
# The notification only fires when the set of pending updates changes, so an
# unapplied update doesn't page every day. Opt out per host with
# `homeprod.fwupd.notify = false;`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homeprod.fwupd;
  fwupdmgr = "${config.services.fwupd.package}/bin/fwupdmgr";
  jq = "${pkgs.jq}/bin/jq";
  curl = "${pkgs.curl}/bin/curl";
in
{
  options.homeprod.fwupd.notify = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Check daily for firmware updates and notify via Apprise/ntfy.";
  };

  config = lib.mkMerge [
    { services.fwupd.enable = true; }

    (lib.mkIf cfg.notify {
      systemd.services.fwupd-update-notify = {
        description = "Check for firmware updates and notify via Apprise/ntfy";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          StateDirectory = "fwupd-update-notify";
        };
        script = ''
          set -u
          state=/var/lib/fwupd-update-notify/last

          # Refresh LVFS metadata. Exits non-zero when it is already current.
          ${fwupdmgr} refresh --force --assume-yes >/dev/null 2>&1 || true

          # get-updates exits 2 ("nothing to do") when there are none.
          json=$(${fwupdmgr} get-updates --json --assume-yes 2>/dev/null || true)
          summary=$(printf '%s' "$json" | ${jq} -r '
            [.Devices[]? | select((.Releases // []) | length > 0)
              | "\(.Name): \(.Version // "?") -> \(.Releases[0].Version)"]
            | sort | .[]' 2>/dev/null || true)

          if [ -z "$summary" ]; then
            rm -f "$state"
            exit 0
          fi

          if [ -f "$state" ] && [ "$(cat "$state")" = "$summary" ]; then
            exit 0
          fi

          host=$(${pkgs.hostname}/bin/hostname)
          payload=$(${jq} -n --arg host "$host" --arg body "$summary" '{
            title: "fwupd: firmware updates available on \($host)",
            body: ($body + "\n\nApply with: sudo fwupdmgr update"),
            type: "info",
            tag: "alerts"
          }')

          ${curl} -fsS --http1.1 --max-time 15 -X POST \
            https://apprise.xrs444.net/notify/apprise \
            -H "Content-Type: application/json" \
            -d "$payload"

          printf '%s' "$summary" > "$state"
        '';
      };

      systemd.timers.fwupd-update-notify = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          RandomizedDelaySec = "2h";
          Persistent = true;
        };
      };
    })
  ];
}

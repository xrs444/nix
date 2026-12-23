# Summary: move new 3D print downloads into a Syncthing inbox shared with xsvr1, where the
# cluster's sorter files them into the Printventory library. See router.py.
{
  pkgs,
  lib,
  config,
  ...
}:
let
  inbox = "${config.home.homeDirectory}/3DInbox";
  command = [
    "${pkgs.python3}/bin/python3"
    "${./router.py}"
  ];
  log = "${config.home.homeDirectory}/Library/Logs/print-router.log";
in
{
  # Shared with xsvr1 only (the device is declared by ../syncthing.nix).
  services.syncthing.settings.folders."xrs444-3dinbox" = {
    label = "3D print inbox";
    path = inbox;
    devices = [ "xsvr1" ];
  };

  launchd.agents.print-router = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      ProgramArguments = command;
      StartInterval = 15;
      StandardOutPath = log;
      StandardErrorPath = log;
    };
  };

  systemd.user = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    services.print-router = {
      Unit.Description = "Move new 3D print downloads to the sync inbox";
      Service = {
        Type = "oneshot";
        ExecStart = lib.escapeShellArgs command;
      };
    };
    timers.print-router = {
      Unit.Description = "Run print-router";
      Timer = {
        OnStartupSec = "30s";
        OnUnitActiveSec = "15s";
        AccuracySec = "1s";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}

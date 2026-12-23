# print-router

Moves new 3D print and CAD downloads (and ZIPs containing them) from `~/Downloads` to `~/3DInbox`,
which Syncthing shares with xsvr1. Imported for xlt1-t and xdt1-t in `homemanager/users/xrs444`.

- Runs every 15s (launchd on macOS, systemd user timer on NixOS). macOS log: `~/Library/Logs/print-router.log`.
- Files present on the first run are ignored (`~/.local/state/print-router/baseline.json`).
- Tests: `python3 -m unittest test_router`.

Sorting happens in the cluster: flux `apps/media/printventory/`.

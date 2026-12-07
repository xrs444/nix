# Summary: Table-driven Syncthing device/folder declaration, keyed by username. Reusable per-user
# (e.g. a future Samantha entry) without duplicating logic — see the "obsidian vault" plan doc.
{
  pkgs,
  lib,
  username,
  ...
}:
let
  # Per-user vault mesh definitions. Add a user's entry here (and import this
  # file from their homemanager/users/<name>/default.nix) to onboard them —
  # no duplicated Syncthing logic needed. Only xrs444 is populated today; a
  # future `samantha = { ... };` entry (her own folder/device set) is the
  # whole diff needed to bring her onto the same pattern.
  vaultMeshes = {
    xrs444 = {
      folderId = "xrs444-obsidian";
      folderLabel = "Obsidian";
      # Confirmed live 2026-07-21 via the Syncthing GUI on xlt1-t: the
      # folder's local path there is literally `~/Documents/Obsidian/xrs444`
      # (note the nested "xrs444" segment and capital O — macOS's default
      # case-insensitive filesystem means the capitalization doesn't matter
      # functionally, but this matches the confirmed live value exactly).
      # xdt1-t's path is a separate, independent local choice (no existing
      # data there yet, so no matching requirement) carried over unchanged
      # from the prior host-level syncthing.nix.
      folderPath =
        if pkgs.stdenv.hostPlatform.isDarwin then
          "/Users/${username}/Documents/Obsidian/${username}"
        else
          "/home/${username}/Documents/obsidian";
      # Device IDs are public keys, not secrets — safe to commit in plain text.
      devices = {
        xsvr1 = {
          id = "BMTUKUC-2EHB5GN-WTM2QFG-WMGNNUC-3EBYPX7-BTHGYX5-7C6SU72-FAEU7AI";
          # xsvr1 is the mesh hub/introducer on every existing member's config.
          introducer = true;
        };
        xlt1-t = {
          id = "KR5364I-V6A6WVX-JXQS3XX-IQROL3Q-E654SM3-UVYOZZ3-L5XMEQ7-IOUHKQV";
        };
        # xdt1-t's full device ID — fill in once confirmed (short form
        # IQ2OA2T seen in xsvr1's pod logs is truncated, not usable here).
        xdt1-t = {
          id = "IQ2OA2T-XE3O23R-FDHNVHS-KTM35FF-Q3ZMZYS-BMS4RLP-GIN5PLB-APVJ7QK";
        };
        # Mobile devices, out-of-band (no nix/flux management), just
        # registered here so they're trusted on every nix-managed host.
        # 2026-08-03: replaced the old "munin" entry (X4L5ZWN-...) -- that
        # device ID never matched either of the two real phone/tablet
        # installs (confirmed via their own Settings/Identification
        # screens); it was almost certainly an old/retired device still
        # quietly running Syncthing via the BasicSync Android app in the
        # background. It never completed a folder-share handshake (no
        # index exchange ever logged on xsvr1), so no vault data reached
        # it. Removed rather than investigated further.
        munin = {
          id = "QRAATSP-VFTEBEF-IDE2KSU-T4AWPLU-MACEMWG-XLWWTZO-TEC2TUY-PH77ZQU";
        };
        hugin = {
          id = "NPX6BFZ-QFKNTPA-22YOZDL-R7JCSWC-NJMOWXD-3HCYDKH-PHBOTEX-R2T4DAO";
        };
      };
    };
  };

  mesh = vaultMeshes.${username} or null;
in
lib.mkIf (mesh != null) {
  services.syncthing = {
    enable = true;
    # Reconcile the declared device/folder list via the REST config API on
    # every activation (drift correction) — same semantics as the old
    # NixOS-only module this supersedes. Deliberately no `configDir`/`cert`/
    # `key` option is set: the module's own built-in path-detection
    # (Darwin: ~/Library/Application Support/Syncthing; Linux: prefers
    # whichever of ~/.local/state/syncthing or ~/.config/syncthing already
    # has a config.xml) already lands on each host's existing identity
    # location with zero extra config — that's what preserves the existing
    # device IDs (KR5364I on xlt1-t, IQ2OA2T on xdt1-t) across this switch.
    overrideDevices = true;
    overrideFolders = true;
    guiAddress = "127.0.0.1:8384";
    # nixpkgs' pkgs.syncthing is pinned at 2.0.15 (config format v51) here,
    # while xlt1-t's pre-existing config.xml was last written by a newer
    # brew-cask build (2.1.x, config format v52) -- syncthing refuses to
    # load a newer-versioned config with an older binary as a safety check.
    # v51->v52 is a minor, backward-read-compatible bump; this is Syncthing's
    # own documented override for exactly this case (confirmed via the
    # daemon's own error message: "if this is expected, use
    # --allow-newer-config to override"). Revisit if nixpkgs' syncthing is
    # ever bumped past 2.1.x, at which point this becomes unnecessary.
    extraOptions = [ "--allow-newer-config" ];
    settings = {
      devices = mesh.devices;
      folders.${mesh.folderId} = {
        label = mesh.folderLabel;
        devices = builtins.attrNames mesh.devices;
        path = mesh.folderPath;
      };
    };
  };
}

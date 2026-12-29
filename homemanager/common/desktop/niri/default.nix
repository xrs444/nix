{ pkgs, lib, ... }:
{
  imports = [ ./modes ];

  # awww: swww was renamed upstream (nixpkgs 26.11), binaries are awww / awww-daemon.
  home.packages = [ pkgs.awww ];

  # Wallpaper daemon — runs for the lifetime of the graphical session.
  # Mode-specific wallpaper services (in modes/) depend on this and call `awww img`.
  systemd.user.services.awww-daemon = {
    Unit = {
      Description = "awww wallpaper daemon";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${pkgs.awww}/bin/awww-daemon";
      Restart = "on-failure";
      RestartSec = 1;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  xdg.configFile = {
    "niri/config.kdl" = {
      force = true;
      text = ''
        input {
            keyboard {
                xkb {
                    layout "us"
                }
            }
            touchpad {
                tap
                natural-scroll
            }
        }

        environment {
            QT_QPA_PLATFORM "wayland"
            // Tell noctalia-shell to use the swaylock PAM service for the lock screen.
            // Without this it auto-detects "login", which works but "swaylock" is the
            // purpose-built Wayland locker service and avoids subtle pam_unix differences.
            NOCTALIA_PAM_SERVICE "swaylock"
        }

        // Binary renamed noctalia-shell -> noctalia with the nixpkgs v5 rename
        // (2026-10-22); update this alongside the package attr in desktop.nix.
        spawn-at-startup "noctalia"

        // Monitor layout (xdt1-t). Positions are in logical pixels. All outputs
        // run at scale 1.0 (no fractional scaling) — xwayland-satellite has no
        // native XWayland scale support, so any fractional output scale mis-
        // renders XWayland windows (previously hit both Steam's own UI and
        // Minecraft: cropped rendering / cursor-to-UI misalignment on DP-5/DP-6
        // when they were scale 1.5). Scale 1.0 everywhere removes the bug at
        // the root instead of pinning individual apps to a scale-1.0 output.
        // GPU wiring: NVIDIA card has DP-5, DP-6 (4K Dells) and HDMI-A-2 (1600x1200
        // Dell via HDMI extender); AMD card has DP-1 (1080p OBS monitoring feed).
        // HDMI-A-2: 1600x1200 → logical 1600×1200
        // DP-5: 4K portrait (2160×3840 after 270° rotation) → logical 2160×3840
        // DP-6: 4K landscape (3840×2160) → logical 3840×2160
        // DP-1: 1920×1080 → logical 1920×1080
        output "HDMI-A-2" {
            // Far left — 1600×1200, top edge aligns with DP-5. The extender's EDID
            // only advertises 4K modes, so the mode is forced with the standard VESA
            // DMT 1600x1200@60 timing. niri's auto-generated CVT timing (161 MHz) and
            // the reduced-blanking one (130.25 MHz) are both rejected by the driver
            // (DRM atomic TestFailed); this one is accepted.
            modeline 162.000 1600 1664 1856 2160 1200 1201 1204 1250 "+hsync" "+vsync"
            position x=0 y=0
            transform "normal"
            scale 1.0
        }
        output "DP-5" {
            // Centre — 4K portrait; x = HDMI-A-2 logical width (1600)
            // Explicit scale 1.0 required — niri auto-picks ~1.5 for this 27" 4K
            // panel's DPI when no scale is set, it does NOT default to 1.0.
            position x=1600 y=0
            transform "270"
            scale 1.0
        }
        output "DP-6" {
            // Far right — 4K landscape, centred on DP-5
            // x = 1600 + DP-5 logical width (2160) = 3760
            // y = (DP-5 logical height − DP-6 logical height) / 2 = (3840 − 2160) / 2 = 840
            // Explicit scale 1.0 required — see DP-5 above.
            position x=3760 y=840
            transform "normal"
            scale 1.0
        }
        output "DP-1" {
            // OBS monitoring feed (AMD) — below HDMI-A-2, bottom edge aligns with DP-5
            // y = DP-5 logical height − DP-1 logical height = 3840 − 1080 = 2760
            position x=0 y=2760
            transform "normal"
            scale 1.0
        }

        // Per-mode overrides (keybinds, outputs, spawn-at-startup)
        include "~/.config/niri/active-mode.kdl"

        // Dual-GPU: NVIDIA is primary. Force rendering on NVIDIA so outputs on
        // renderD129 get direct local rendering instead of a cross-GPU copy that
        // lacks implicit sync, which causes corruption on NVIDIA screens.
        debug {
            render-drm-device "/dev/dri/renderD129"
        }

      binds {
          // Applications
          Mod+T { spawn "foot"; }
          Mod+D { spawn "fuzzel"; }

          // Window management
          Mod+Q { close-window; }
          Mod+F { maximize-column; }
          Mod+Shift+F { fullscreen-window; }

          // Focus — vim-style
          Mod+H { focus-column-left; }
          Mod+L { focus-column-right; }
          Mod+J { focus-window-or-workspace-down; }
          Mod+K { focus-window-or-workspace-up; }

          // Move windows
          Mod+Shift+H { move-column-left; }
          Mod+Shift+L { move-column-right; }
          Mod+Shift+J { move-window-down-or-to-workspace-down; }
          Mod+Shift+K { move-window-up-or-to-workspace-up; }

          // Workspaces
          Mod+1 { focus-workspace 1; }
          Mod+2 { focus-workspace 2; }
          Mod+3 { focus-workspace 3; }
          Mod+4 { focus-workspace 4; }
          Mod+5 { focus-workspace 5; }
          Mod+Shift+1 { move-window-to-workspace 1; }
          Mod+Shift+2 { move-window-to-workspace 2; }
          Mod+Shift+3 { move-window-to-workspace 3; }
          Mod+Shift+4 { move-window-to-workspace 4; }
          Mod+Shift+5 { move-window-to-workspace 5; }

          // Screenshots
          Print { screenshot; }
          Ctrl+Print { screenshot-screen; }
          Alt+Print { screenshot-window; }

          // Workflow mode switcher (base / OBS / LLM / gaming) — fuzzel menu
          Mod+Shift+M { spawn "wolf-mode" "menu"; }

          // Session
          Mod+Shift+E { quit; }
          Mod+Shift+Slash { show-hotkey-overlay; }
      }
    '';
    };

    # Mode fragment files — wolf-mode (modes/switcher.nix) copies one of these onto
    # active-mode.kdl on switch/login.
    "niri/modes/base.kdl" = {
      force = true;
      text = ''
        // base mode
        output "DP-1" {
            off
        }
      '';
    };
    "niri/modes/obs.kdl" = {
      force = true;
      text = ''
        // OBS mode — OBS itself opens on HDMI-A-2 (Dell); DP-1 (AMD, 1080p) is
        // reserved for the OBS Fullscreen Projector (Preview). The projector rule
        // comes second so it overrides the general OBS rule for that window.
        window-rule {
            match app-id="com.obsproject.Studio"
            open-on-output "HDMI-A-2"
        }
        window-rule {
            match app-id="com.obsproject.Studio" title="Fullscreen Projector"
            open-on-output "DP-1"
            open-fullscreen true
            open-focused false
        }
      '';
    };
    "niri/modes/llm.kdl" = {
      force = true;
      text = ''
        // LLM mode
        output "DP-1" {
            off
        }
      '';
    };
    "niri/modes/gaming.kdl" = {
      force = true;
      text = ''
        // Gaming mode — second monitor off, gamescope gets a dedicated fullscreen slot
        output "DP-1" {
            off
        }
        // gamescope's nested Wayland toplevel reports app_id: null (confirmed via
        // `niri msg -j windows`) — its title is just the wrapped game's title, which
        // varies per game, so neither app-id nor title can reliably match it directly.
        // niri has no documented matcher for "app-id is unset" (checked the wiki), so
        // this instead matches every window and excludes the other apps expected to
        // appear in Gaming mode. Steam already gets pinned to DP-1 by the global rule
        // above regardless, so excluding it here is just to keep it off DP-6.
        window-rule {
            match app-id="gamescope"
            match title=".*"
            exclude app-id="steam"
            exclude app-id="foot"
            exclude app-id="org.wezfurlong.wezterm"
            exclude app-id="fuzzel"
            open-fullscreen true
            open-on-output "DP-6"
        }

        // gamescope has a known, unresolved upstream bug (reproduced on KDE too, not
        // niri-specific — see forum.level1techs.com/t/gamescope-goes-to-the-wrong-
        // display-when-switching-to-full-screen) where the actual fullscreen commit
        // (once the game's real resolution is known, after the loading splash) can
        // retarget to a different output than where it was originally placed, even
        // though the window opens on the correct output initially. `--display-index`
        // does not fix this (tried 0-4 on xdt1-t; none reliably landed on DP-6).
        // No niri-side or gamescope-side fix exists, so this is a manual recovery
        // bind — press it if the game jumps to the wrong monitor after loading.
        binds {
            Mod+Shift+G { move-window-to-monitor "DP-6"; }
        }
      '';
    };
  };

  # Ensure active-mode.kdl is a real file (not a symlink) before niri's include
  # directive is evaluated. It must be a real file so that wolf-mode (modes/switcher.nix)
  # can overwrite its contents in place on switch — niri watches the file for changes,
  # but retargeting a symlink does not reliably trigger that watch, and config.kdl
  # itself is a read-only store symlink so it can't be touched to force a reload.
  # Only replace it here if it's missing or still the old symlink form from a prior
  # generation — an existing real file means wolf-mode already recorded a chosen mode,
  # and a rebuild shouldn't reset that back to base.
  home.activation.initNiriActiveMode = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    target="$HOME/.config/niri/active-mode.kdl"
    base="$HOME/.config/niri/modes/base.kdl"
    if [ -L "$target" ] || [ ! -e "$target" ]; then
      if [ -e "$base" ]; then
        install -m644 "$base" "$target"
      fi
    fi
  '';

  # One-shot service that fires after the graphical session starts and restores
  # whichever workflow mode was last selected via wolf-mode (modes/switcher.nix).
  systemd.user.services.mode-activate = {
    Unit = {
      Description = "Restore last-selected workflow mode";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/bash -c 'wolf-mode restore'";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}

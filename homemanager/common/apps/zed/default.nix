# Summary: Zed editor via Home Manager, mirroring the VS Code setup (font, whitespace, autosave, nix/nil+nixfmt, Catppuccin Mocha) on xlt1-t and xdt1-t.
{
  pkgs,
  ...
}:
{
  programs.zed-editor = {
    enable = true;

    # Installed by Zed on first launch (needs network). Theme + icon theme
    # selection comes from catppuccin-nix (catppuccin.zed, autoEnable), which
    # also appends "catppuccin-icons" to this list.
    extensions = [
      "ansible"
      "catppuccin"
      "catppuccin-icons"
      "nix"
      "powershell"
      "toml"
    ];

    # Language servers / formatters Zed finds on PATH (same tools the VS Code
    # module installs, wrapped so Zed sees them regardless of launch method).
    extraPackages = with pkgs; [
      nil
      nixfmt
      bash-language-server
      shellcheck
      shfmt
    ];

    userSettings = {
      # Fonts / editor appearance (VS Code: SpaceMono Nerd Font Mono, 16, ligatures)
      buffer_font_family = "SpaceMono Nerd Font Mono";
      buffer_font_size = 16;
      buffer_font_features.calt = true;
      ui_font_size = 16;
      show_whitespaces = "all";
      wrap_guides = [
        80
        88
      ];
      colorize_brackets = true;
      indent_guides = {
        enabled = true;
        coloring = "indent_aware";
      };

      # Saving (VS Code: afterDelay 60s, final newline, trim trailing whitespace)
      autosave.after_delay.milliseconds = 60000;
      ensure_final_newline_on_save = true;
      remove_trailing_whitespace_on_save = true;
      format_on_save = "on";

      # Privacy / updates (VS Code: telemetry off, update.mode none; Nix manages the binary)
      telemetry = {
        diagnostics = false;
        metrics = false;
      };
      auto_update = false;
      # No Copilot-style inline completions (VS Code Copilot was removed).
      features.edit_prediction_provider = "none";

      # Terminal / env (VS Code: fish terminal, direnv extension)
      terminal.shell.program = "fish";
      load_direnv = "shell_hook";
      restore_on_startup = "last_workspace";

      # Nix: nil LSP + nixfmt, 2-space, same as VS Code [nix] block
      languages.Nix = {
        tab_size = 2;
        language_servers = [
          "nil"
          "!nixd"
        ];
        formatter.external = {
          command = "nixfmt";
          arguments = [ ];
        };
      };
      lsp.nil.settings.formatting.command = [ "nixfmt" ];
    };
  };
}

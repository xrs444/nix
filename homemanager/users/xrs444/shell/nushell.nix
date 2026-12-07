# Nushell as a secondary interactive shell for xrs444, plus carapace completions.
# fish stays the login shell everywhere (modules/users/xrs444.nix,
# hosts/darwin/default.nix) — start nushell with `nu`.
{ ... }:
{
  programs.nushell = {
    enable = true;
    # home.stateVersion is 25.05: HM only defaults this to true from 26.11 and
    # warns until it is set explicitly. true = nushell gets home.sessionVariables
    # (and the system environment) like fish does.
    loadSessionVariables = true;
    settings.show_banner = false;
    shellAliases.j = "just";
  };

  # starship and atuin pick up nushell automatically
  # (home.shell.enableNushellIntegration defaults to true).
  programs.carapace = {
    enable = true;
    enableNushellIntegration = true;
    # Off for fish: `carapace _carapace fish | source` would replace fish's own
    # completions for every command carapace knows. Flip to true to opt in.
    enableFishIntegration = false;
    enableBashIntegration = false;
    enableZshIntegration = false;
    # Fall back to fish's / bash's own completers for commands carapace has no spec for.
    environment.CARAPACE_BRIDGES = "fish,bash";
  };
}

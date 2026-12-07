{ pkgs, ... }:
{
  programs.fish = {
    enable = pkgs.stdenv.hostPlatform.isLinux;

    # Force XDG_RUNTIME_DIR to match the actual current user, not whatever
    # was inherited from a parent session (e.g. `sudo su - xrs444` from
    # thomas-local leaves a stale /run/user/<other-uid> in the environment,
    # which breaks `just`'s runtime dir with a permission error).
    interactiveShellInit = ''
      set -gx XDG_RUNTIME_DIR /run/user/(id -u)
    '';

    # just's fish completions come from the package itself
    # (share/fish/vendor_completions.d), so no `just --completions fish | source`.
    shellAliases.j = "just";

    # Show a hint when entering a directory with a justfile.
    functions.__auto_just_hint = {
      onVariable = "PWD";
      body = ''
        if test -f justfile -o -f Justfile -o -f .justfile
          echo "💡 Justfile detected! Run 'just' or 'just --list' to see available commands"
        end
      '';
    };
  };
}

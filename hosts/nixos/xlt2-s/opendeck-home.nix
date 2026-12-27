# Summary: Samantha's OpenDeck setup for the Soomfon Stream Controller SE — akp03 plugin, autostart and seed profile.
{ lib, pkgs, ... }:
let
  plugin = pkgs.fetchzip {
    url = "https://github.com/4ndv/opendeck-akp03/releases/download/v0.12.0/opendeck-akp03.plugin.zip";
    hash = "sha256-77+I4JuKWL+KIjVtVTu6qgSTnWGAqVTisYdBgaXEBYk=";
    stripRoot = false;
  };
  pluginDir = "st.lynx.plugins.opendeck-akp03.sdPlugin";

  # "n3-" + the USB serial of this particular controller.
  deviceId = "n3-C511D3784117";

  starter = "plugins/com.amansprojects.starterpack.sdPlugin";
  runIcon = "${starter}/icons/runCommand.png";

  state = image: text: {
    inherit image text;
    name = "";
    image_scale = 100;
    background_colour = "#000000";
    show = true;
    colour = "#FFFFFF";
    stroke_colour = "#000000";
    alignment = "bottom";
    family = "Liberation Sans";
    style = "Regular";
    size = 16;
    stroke_size = 3;
    underline = false;
  };

  # A starter pack "Run Command" instance; commands run on the host via flatpak-spawn.
  runCommand =
    {
      controller,
      position,
      text,
      image ? runIcon,
      down ? "",
      rotate ? "",
    }:
    {
      action = {
        name = "Run Command";
        uuid = "com.amansprojects.starterpack.runcommand";
        plugin = "com.amansprojects.starterpack.sdPlugin";
        tooltip = "Run a command";
        icon = runIcon;
        disable_automatic_states = false;
        visible_in_action_list = true;
        supported_in_multi_actions = true;
        property_inspector = "${starter}/propertyInspector/runCommand.html";
        controllers = [
          "Keypad"
          "Encoder"
        ];
        states = [ (state runIcon "") ];
      };
      context = "${controller}.${toString position}.0";
      states = [ (state image text) ];
      current_state = 0;
      settings = {
        inherit down rotate;
        up = "";
        file = "";
        show = false;
      };
      children = null;
    };

  # Keys 0-5 have screens, 6-8 don't. Encoders: 0 left, 1 big/top, 2 right.
  profile = pkgs.writeText "opendeck-default.json" (
    builtins.toJSON {
      keys = [
        (runCommand {
          controller = "Keypad";
          position = 0;
          text = "Minecraft";
          image = "homeprod/minecraft.svg";
          down = "setsid -f prismlauncher";
        })
        (runCommand {
          controller = "Keypad";
          position = 1;
          text = "Hermes-S";
          down = "xdg-open https://hermes-s.xrs444.net";
        })
      ]
      ++ lib.replicate 7 null;
      sliders = [
        null
        (runCommand {
          controller = "Encoder";
          position = 1;
          text = "Volume";
          down = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
          # %d is replaced with the signed tick count.
          rotate = "t=%d; s=+; [ $t -lt 0 ] && s=-; wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ $((\${t#-} * 5))%$s";
        })
        null
      ];
      infobars = [ ];
    }
  );
in
{
  # Real copies, not home.file symlinks: the Flatpak sandbox can't see /nix/store.
  # The profile is only seeded once, so later edits in OpenDeck are kept.
  home.activation.opendeck = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    cfg="$HOME/.var/app/me.amankhanna.opendeck/config/opendeck"

    if ! cmp -s ${plugin}/${pluginDir}/manifest.json "$cfg/plugins/${pluginDir}/manifest.json"; then
      run mkdir -p "$cfg/plugins"
      run rm -rf "$cfg/plugins/${pluginDir}"
      run cp -r --no-preserve=mode ${plugin}/${pluginDir} "$cfg/plugins/"
      run chmod +x "$cfg/plugins/${pluginDir}/opendeck-akp03-linux"
    fi

    run install -Dm644 ${pkgs.prismlauncher}/share/icons/hicolor/scalable/apps/org.prismlauncher.PrismLauncher.svg "$cfg/homeprod/minecraft.svg"

    if [ ! -e "$cfg/profiles/${deviceId}/Default.json" ]; then
      run install -Dm644 ${profile} "$cfg/profiles/${deviceId}/Default.json"
    fi
  '';

  xdg.configFile."autostart/opendeck.desktop".text = ''
    [Desktop Entry]
    Type=Application
    Name=OpenDeck
    Exec=flatpak run me.amankhanna.opendeck --hide
  '';
}

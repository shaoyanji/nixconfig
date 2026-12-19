# A dwl session any host can adopt: NixOS's `programs.dwl` plus the package and the
# clients. Keybinds `modules/config/dwl/config.h`, launcher `modules/scripts/fleet-menu.sh`,
# host procedure `.agents/deploy/hosts/netbook.md`.
{
  self,
  config,
  lib,
  options,
  pkgs,
  user,
  ...
}: let
  cfg = config.profiles.dwlDesktop;
  homeManagerOption =
    if options ? home-manager.users
    then "home-manager"
    else null;
  cursorPackage = pkgs.bibata-cursors;
  cursorTheme = "Bibata-Modern-Ice";
  cursorSize = toString cfg.cursorSize;
  frieren = {
    bg = "2b2f27";
    surface = "3b4437";
    muted = "565f51";
    text = "d7dacd";
    soft = "9ea694";
    accent = "b8c975";
    accentDeep = "8f9c72";
    rust = "a86a5e";
    brightRust = "c98b7c";
    brightAccent = "d0dc98";
    brightSoft = "a8b88a";
    blue = "7f97a3";
    brightBlue = "9db4c0";
    mauve = "9d879b";
    brightMauve = "b8a3b6";
    teal = "7fa39a";
    brightTeal = "9dc0b7";
    white = "f0f2e6";
  };
  waylockThemed = pkgs.writeShellScriptBin "waylock" ''
    exec ${pkgs.waylock}/bin/waylock \
      -init-color 0x${frieren.bg} \
      -input-color 0x${frieren.soft} \
      -fail-color 0x${frieren.rust} \
      "$@"
  '';
  fleetMenu = import self.modules."scripts.fleet-menu" {inherit pkgs;};
  appimageMenu = import self.modules."scripts.appimage-menu" {inherit pkgs;};
  bountystashWallpaper = import self.modules."scripts.bountystash-wallpaper" {inherit pkgs;};

  screenshot = pkgs.writeShellApplication {
    name = "dwl-screenshot";
    runtimeInputs = with pkgs; [
      coreutils
      grim
      libnotify
      slurp
      wl-clipboard
    ];
    text = ''
      set -euo pipefail

      mode="''${1:-region}"
      dir="''${SCREENSHOT_DIR:-$HOME/Pictures/Screenshots}"
      mkdir -p "$dir"
      file="$dir/$(date +%Y-%m-%d-%H%M%S).png"

      case "$mode" in
        screen) grim "$file" ;;
        region)
          geometry="$(slurp)" || exit 0
          [ -n "$geometry" ] || exit 0
          grim -g "$geometry" "$file"
          ;;
        *)
          echo "usage: dwl-screenshot [region|screen]" >&2
          exit 2
          ;;
      esac

      wl-copy <"$file"
      notify-send -a screenshot -i "$file" "Screenshot" "$(basename "$file") is on the clipboard"
    '';
  };

  clamshellScript = pkgs.writeShellApplication {
    name = "dwl-clamshell";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      wlr-randr
    ];
    text = ''
      set -euo pipefail

      internal="$1"
      external="''${2:-}"
      state_file="''${LID_STATE_FILE:-/proc/acpi/button/lid/LID/state}"
      last_key=""

      while :; do
        state="$(awk '$1 == "state:" {print $2}' "$state_file" 2>/dev/null || true)"
        present=1
        if [ -n "$external" ]; then
          if wlr-randr 2>/dev/null | grep -q "^$external "; then
            present=1
          else
            present=0
          fi
        fi
        key="$state/$present"

        if [ "$key" != "$last_key" ]; then
          case "$state" in
            closed)
              if [ "$present" = 0 ]; then
                last_key="$key"
              elif wlr-randr --output "$internal" --off; then
                last_key="$key"
              fi
              ;;
            open)
              if wlr-randr --output "$internal" --on; then
                last_key="$key"
              fi
              ;;
          esac
        fi

        sleep 1
      done
    '';
  };

  # The shared config.h is written for dwl 0.9 — it carries the axes[] table and
  # `snap`, which 0.8 does not compile. A host whose nixpkgs still ships 0.8
  # (netbook pins c5c4a43 for scripted initrd) grafts the 0.9 source onto its
  # package, with wlroots_0_20 standing in for the 0.19 input dwl 0.9 moved to.
  dwlBase =
    if lib.versionOlder pkgs.dwl.version "0.9"
    then
      (pkgs.dwl.override {wlroots_0_19 = pkgs.wlroots_0_20;}).overrideAttrs (_: {
        version = "0.9";
        src = pkgs.fetchFromCodeberg {
          owner = "dwl";
          repo = "dwl";
          rev = "v0.9";
          hash = "sha256-PYBOi/A9n1611XBEaZW9PolSfjwe1KWoI2VbVrS2s0Q=";
        };
      })
    else pkgs.dwl;

  # Spliced host entries go first, which is what makes them shadow the fleet bind
  # for the same key (`keybinding()` returns the first entry matching mod + keysym).
  # Handed to `programs.dwl.package`, never added to a PATH: the deploy that shipped
  # a wrapper around `pkgs.dwl` ran stock dwl and answered no keybind.
  dwl =
    (dwlBase.override {
      configH =
        builtins.replaceStrings
        ["/* @EXTRA_KEYBINDS@ */"]
        [cfg.extraKeybinds]
        (builtins.readFile ../config/dwl/config.h);
    }).overrideAttrs
    (old: {
      postPatch =
        (old.postPatch or "")
        + "\n"
        + ''
          substituteInPlace dwl.c --replace-fail \
            'libinput_device_config_scroll_set_natural_scroll_enabled(device, natural_scrolling);' \
            'libinput_device_config_scroll_set_natural_scroll_enabled(device, natural_scroll_for_device(device));'
        ''
        + lib.optionalString (cfg.cursorSize != null) ''
          substituteInPlace dwl.c --replace-fail \
            'wlr_xcursor_manager_create(NULL, 24)' \
            'wlr_xcursor_manager_create(getenv("XCURSOR_THEME"), ${cursorSize})' \
            --replace-fail 'setenv("XCURSOR_SIZE", "24", 1)' 'setenv("XCURSOR_SIZE", "${cursorSize}", 1)'
        '';
    });

  wallpaperLine =
    if cfg.wallpaperSource == "bountystash"
    then "${bountystashWallpaper}/bin/bountystash-wallpaper &"
    else if cfg.wallpaper == null
    then ""
    else if lib.hasPrefix "/" cfg.wallpaper
    then "swaybg -m fill -i ${lib.escapeShellArg cfg.wallpaper} &"
    else "swaybg -c ${lib.escapeShellArg cfg.wallpaper} &";

  # One line per entry, run through sh by name: what resolves them is the PATH
  # this session inherited from the login shell, which home-manager puts
  # ~/.local/bin first on — where a user's own tools live.
  autostartLines = lib.concatMapStringsSep "\n" (cmd: "      sh -c ${lib.escapeShellArg cmd} &") cfg.autostart;

  renderDrmDeviceLine = lib.optionalString (cfg.renderDrmDevice != null) ''
    export WLR_RENDER_DRM_DEVICE=${lib.escapeShellArg cfg.renderDrmDevice}
  '';

  clamshellLine = lib.optionalString (cfg.clamshellInternalOutput != null) ''
    ${clamshellScript}/bin/dwl-clamshell ${lib.escapeShellArg cfg.clamshellInternalOutput} ${lib.escapeShellArg (
      if cfg.clamshellExternalOutput == null
      then ""
      else cfg.clamshellExternalOutput
    )} &
  '';

  # dwl publishes WAYLAND_DISPLAY only once its socket exists, and this slot runs
  # before dwl does, so the clients wait for the socket in the background and
  # export the name dwl actually chose: wayland-0 is what libwayland guesses,
  # not what `wl_display_add_socket_auto` promises.
  sessionCommands = ''
    export TERMINAL=foot
    export XDG_SESSION_TYPE=wayland
    export XDG_SESSION_DESKTOP=dwl
    export XDG_CURRENT_DESKTOP=dwl
    ${lib.optionalString (cfg.cursorSize != null) ''
      export XCURSOR_THEME=${cursorTheme}
      export XCURSOR_SIZE=${cursorSize}
      export XCURSOR_PATH="${cursorPackage}/share/icons''${XCURSOR_PATH:+:$XCURSOR_PATH}"
      systemctl --user import-environment XCURSOR_THEME XCURSOR_SIZE XCURSOR_PATH
    ''}
    ${renderDrmDeviceLine}

    (
      for _ in $(seq 1 300); do
        for sock in "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/wayland-*; do
          [ -S "$sock" ] || continue
          export WAYLAND_DISPLAY="''${sock##*/}"
          # The socket FILE outlives the compositor, so the file is only a hint and
          # swayidle — started first, as a client this session needs anyway — is the
          # proof: the set below waits for it to stay up. `.agents/deploy/hosts/netbook.md`
          swayidle -w timeout 600 ${waylockThemed}/bin/waylock before-sleep ${waylockThemed}/bin/waylock &
          idle=$!
          sleep 0.3
          kill -0 "$idle" 2>/dev/null || continue

          ${wallpaperLine}
    ${autostartLines}
    ${clamshellLine}
          exit 0
        done
        sleep 0.1
      done
    ) &
  '';
in {
  # `services.xs-notify` rode this chain for option surface nobody on
  # netbook/fern/scratch sets; delphi, the one setter, imports it directly
  # (chain-split 2026-11-24).
  options.profiles.dwlDesktop = {
    enable = lib.mkEnableOption "a dwl session with launcher and wallpaper";

    user = lib.mkOption {
      type = lib.types.str;
      default = user.name;
      description = "Account the session autologins as.";
    };

    wallpaper = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "#${frieren.bg}";
      description = ''
        Frieren base colour as a colour (swaybg -c), an absolute path for an
        image (swaybg -m fill -i), or null for none.
      '';
    };

    wallpaperSource = lib.mkOption {
      type = lib.types.enum ["static" "bountystash"];
      default = "static";
      description = "Wallpaper lane: static (colour/path) or bountystash (shared Cloudinary webpull).";
    };

    extraKeybinds = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Key[] entries spliced into the shared keymap (modules/config/dwl/config.h)
        at its @EXTRA_KEYBINDS@ marker. They are inserted first, and dwl takes the
        first match, so an entry here shadows the fleet binding for that key.
      '';
    };

    font = lib.mkOption {
      type = lib.types.str;
      default = "JetBrainsMono NFM:size=11";
      description = ''
        foot's `font` setting, in fontconfig form. The family is the one
        `fonts.packages` installs; the size is a host's call, because the same
        11 is cramped on a 1024x600 panel and stingy on a 1440p monitor.
      '';
    };

    cursorSize = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = "Set the Bibata cursor size in logical pixels, or leave the session defaults unchanged.";
    };

    renderDrmDevice = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/dev/dri/by-path/pci-0000:04:00.0-render";
      description = ''
        DRM render node exported as WLR_RENDER_DRM_DEVICE before dwl starts.
        DisplayLink/EVDI outputs have no render node of their own; pinning the
        real GPU's render node lets wlroots render there and copy frames onto
        the evdi KMS device instead of modesetting a black screen.
      '';
    };

    clamshellInternalOutput = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "eDP-1";
      description = ''
        Laptop panel switched off while the ACPI lid is closed. Null disables
        clamshell output management.
      '';
    };

    clamshellExternalOutput = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "DVI-I-1";
      description = ''
        External output that must be present before clamshellInternalOutput is
        switched off. Null means close the panel on lid close without checking
        for an external display.
      '';
    };

    autostart = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        Commands the session runs once the Wayland socket exists, with the same
        environment the compositor gets. Entries are shell command lines, and a
        notification daemon belongs here rather than in this profile: which one
        is a host's choice, and two daemons would race for the same bus name.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # The xs-notify toaster was rewritten to a Telegram lane on delphi
    # (ea0e6766): the profile's toast flag went with it.
    programs.dwl = {
      enable = true;
      package = dwl;
      extraSessionCommands = sessionCommands;
    };

    programs.dconf.enable = lib.mkIf (homeManagerOption != null && cfg.cursorSize != null) true;

    ${homeManagerOption}.users.${cfg.user} = lib.mkIf (cfg.cursorSize != null) {
      gtk.enable = lib.mkDefault true;
      home.pointerCursor = {
        package = cursorPackage;
        name = cursorTheme;
        size = cfg.cursorSize;
        gtk.enable = true;
        x11.enable = true;
      };
    };

    environment.systemPackages =
      [
        fleetMenu
        appimageMenu
        bountystashWallpaper
        pkgs.brightnessctl
        # The notifier a host's `autostart` starts. It is a package and a
        # baseline config rather than a service because a session daemon has to
        # die with the session; two daemons would race for the bus name.
        pkgs.fnott
        pkgs.foot
        pkgs.grim
        pkgs.imv
        screenshot
        pkgs.playerctl
        pkgs.slurp
        pkgs.swayidle
        waylockThemed
        # wl-copy is what the screenshot chords pipe grim into; wtype is what a
        # host's dead-key layer types a character with.
        pkgs.wl-clipboard
        pkgs.wmenu
        pkgs.wtype
      ]
      ++ lib.optional (cfg.wallpaper != null || cfg.wallpaperSource == "bountystash") pkgs.swaybg;

    # fnott reads $XDG_CONFIG_HOME/fnott/fnott.ini first and /etc/xdg second, so
    # this is the baseline a host gets for free and a user's own file still wins.
    # The palette is the one this profile already gives foot; there are no
    # per-app sections, because fnott styles by urgency (low/normal/critical).
    environment.etc."xdg/fnott/fnott.ini".text = ''
      title-font=JetBrainsMono Nerd Font:size=11
      summary-font=JetBrainsMono Nerd Font:size=11
      body-font=JetBrainsMono Nerd Font:size=11

      background=${frieren.bg}f2
      title-color=${frieren.text}ff
      summary-color=${frieren.text}ff
      body-color=${frieren.text}ff

      border-color=${frieren.soft}ff
      border-size=2
      border-radius=10

      padding-vertical=12
      padding-horizontal=12
      edge-margin-vertical=8
      edge-margin-horizontal=8

      min-width=360
      max-width=440
      max-height=240
      max-icon-size=48

      anchor=top-right
      default-timeout=5

      [low]
      border-color=${frieren.surface}ff

      [normal]
      border-color=${frieren.soft}ff

      [critical]
      border-color=${frieren.rust}ff
      default-timeout=0
    '';

    fonts = {
      packages = with pkgs; [
        nerd-fonts.jetbrains-mono
        noto-fonts-cjk-sans
        noto-fonts-color-emoji
        noto-fonts # U+1D400–U+1D7FF: the 𝗯𝗼𝗹𝗱/𝘀𝗮𝗻𝘀 letterforms pasted from posts; no CJK family covers them
      ];
      fontconfig.defaultFonts = {
        monospace = ["JetBrainsMono Nerd Font Mono" "JetBrainsMono NFM" "Noto Sans Math"];
        sansSerif = ["Noto Sans" "Noto Sans Math"];
      };
    };

    programs.foot = {
      enable = true;
      settings = {
        main = {
          inherit (cfg) font;
          pad = "12x12 center";
          dpi-aware = "yes";
        };
        cursor = {
          style = "beam";
          blink = "yes";
        };
        colors-dark = {
          foreground = frieren.text;
          background = frieren.bg;
          regular0 = frieren.bg;
          regular1 = frieren.rust;
          regular2 = frieren.accentDeep;
          regular3 = frieren.accent;
          regular4 = frieren.blue;
          regular5 = frieren.mauve;
          regular6 = frieren.teal;
          regular7 = frieren.text;
          bright0 = frieren.muted;
          bright1 = frieren.brightRust;
          bright2 = frieren.brightSoft;
          bright3 = frieren.brightAccent;
          bright4 = frieren.brightBlue;
          bright5 = frieren.brightMauve;
          bright6 = frieren.brightTeal;
          bright7 = frieren.white;
          "selection-foreground" = frieren.bg;
          "selection-background" = frieren.accent;
          cursor = "${frieren.bg} ${frieren.accent}";
          alpha = "0.95";
        };
      };
    };

    programs.appimage = {
      enable = true;
      binfmt = true;
    };

    xdg.portal = {
      enable = lib.mkDefault true;
      extraPortals = [pkgs.xdg-desktop-portal-gtk];
      config.common.default = lib.mkDefault ["gtk"];
      # programs.dwl names `wlr` first for this desktop; the closure carries only
      # the gtk portal, so asking for a backend that is not installed buys a
      # warning at every portal start and nothing else.
      config.dwl.default = ["gtk"];
    };

    services.pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
    };
    security.rtkit.enable = true;
    services.upower.enable = true;
    hardware.graphics.enable = lib.mkDefault true;

    # waylock authenticates through PAM, so it needs a service of its own.
    security.pam.services.waylock = {};

    # No display manager. getty autologins tty1, which gives the session a real
    # logind session (seat, runtime dir, PAM) the way a DM would, and the login
    # shell execs `programs.dwl`'s session wrapper. Measured: SDDM is a Qt stack
    # and greetd + tuigreet were 111 MiB between them, for a machine that logs in
    # one user.
    services.displayManager.sddm.enable = false;
    services.getty.autologinUser = cfg.user;

    # `environment.loginShellInit` is the slot NixOS compiles into /etc/profile
    # (and zsh's equivalent) — /etc/profile.d is NOT read here. Guarded on user,
    # tty and an existing session so ssh, root on the console and a shell inside
    # the desktop are all unaffected.
    environment.loginShellInit = ''
      if [ "$(id -un)" = ${lib.escapeShellArg cfg.user} ] && [ "$(tty)" = /dev/tty1 ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
        exec /etc/xdg/dwl-session
      fi
    '';
  };
}

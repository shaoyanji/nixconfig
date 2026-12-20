# niri: compositor package, keybinds, portals and the spawn targets (kitty, fuzzel).
{
  self,
  pkgs,
  config,
  lib,
  ...
}: let
  bountystashWallpaper = import self.modules."scripts.bountystash-wallpaper" {inherit pkgs;};
in
  # Linux only. The desktop role is shared with nix-darwin (cassini), where a
  # Wayland compositor does not exist and `swayidle` declares no darwin platform —
  # evaluating this module there killed the whole host eval, not just this stack.
  lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    # Use nixpkgs' niri (cached on cache.nixos.org) instead of niri-flake's
    # self-built niri-stable, which pins libdisplay-info_0_2 (removed from
    # nixpkgs, upstream issue sodiboo/niri-flake#1851) and isn't in any cache.
    programs.niri.package = pkgs.niri;

    # Keyboard surface, not a floating GTK panel: monospace, no icons, no radius.
    programs.fuzzel = {
      enable = true;
      settings = {
        main = {
          font = "JetBrainsMono Nerd Font Mono:size=11";
          prompt = "❯ ";
          icons-enabled = false;
          terminal = "kitty";
          lines = 12;
          width = 56;
          horizontal-pad = 10;
          vertical-pad = 8;
          inner-pad = 6;
          show-actions = false;
        };
        border = {
          width = 0;
          radius = 0;
        };
        # Catppuccin Mocha, spelled out key by key. Every key fuzzel knows is
        # set here on purpose: a key left out falls back to fuzzel's own light
        # theme, so one missing line reads as "the launcher is white" rather than
        # as an unset colour (measured on netbook 2026-10-22, where no config at
        # all shipped and fuzzel opened white on a dark desktop).
        colors = {
          background = "1e1e2eff"; # base
          text = "cdd6f4ff"; # text
          prompt = "cba6f7ff"; # mauve
          input = "cdd6f4ff"; # text
          placeholder = "6c7086ff"; # overlay0
          match = "f5c2e7ff"; # pink
          selection = "313244ff"; # surface0
          selection-text = "cdd6f4ff"; # text
          selection-match = "cba6f7ff"; # mauve
          counter = "6c7086ff"; # overlay0
          border = "313244ff"; # surface0
        };
      };
    };

    # GTK portal only (see modules/profiles/base-desktop-environment.nix): the
    # KDE portal stack cost ~466 MiB for a file chooser Nautilus already covers.
    xdg.configFile."xdg-desktop-portal/niri-portals.conf".text = ''
      [preferred]
      org.freedesktop.impl.portal.FileChooser=gtk;
    '';

    # KDE color scheme for portal file picker and other Qt/KDE apps
    xdg.configFile."kdeglobals".text = ''
      [General]
      ColorScheme=CatppuccinFrappeBlue

      [KDE]
      contrast=4

      [WM]
      activeBackground=48, 52, 70
      activeForeground=198, 208, 245
      inactiveBackground=35, 38, 52
      inactiveForeground=165, 173, 206
    '';

    # Kvantum Qt style config — catppuccin-frappe-blue theme
    xdg.configFile."Kvantum/kvantum.kvconfig".text = ''
      [General]
      theme=catppuccin-frappe-blue
    '';

    # Unified Kando menu config: symlinked out-of-store directly to the nixconfig
    # repository so in-GUI menu edits sync across all DMS devices via git.
    xdg.configFile."kando/menus.json".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/Documents/nixconfig/modules/config/kando/menus.json";
    xdg.configFile."kando/menu.json".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/Documents/nixconfig/modules/config/kando/menus.json";

    xdg.configFile."DankMaterialShell/plugins/Sentinel/plugin.json".text = ''
      {
        "id": "sentinel",
        "name": "Fleet Sentinel",
        "description": "Fleet sentinel state from the loopback status.json",
        "version": "1.0.0",
        "author": "Shaoyan Ji",
        "type": "widget",
        "capabilities": ["status"],
        "component": "./Sentinel.qml",
        "icon": "shield",
        "requires_dms": ">=0.1.0"
      }
    '';
    xdg.configFile."DankMaterialShell/plugins/Sentinel/Sentinel.qml".text = ''
      import QtQuick
      import Quickshell
      import qs.Common
      import qs.Widgets
      import qs.Modules.Plugins

      PluginComponent {
        id: root
        property var popoutService: null
        property bool degraded: false
        property int failures: 0
        property int threshold: 3
        property color tone: root.degraded ? Theme.error : Theme.primary

        Timer {
          interval: 30000
          running: true
          repeat: true
          triggeredOnStart: true
          onTriggered: root.poll()
        }

        function poll() {
          var req = new XMLHttpRequest();
          req.open("GET", "http://127.0.0.1/sentinel/status.json", true);
          req.onreadystatechange = function() {
            if (req.readyState !== XMLHttpRequest.DONE) return;
            var next = root.degraded;
            if (req.status === 200) {
              root.failures = 0;
              try { next = JSON.parse(req.responseText).state === "degraded"; }
              catch (e) { next = true; }
            } else {
              root.failures += 1;
              if (root.failures >= root.threshold) next = true;
            }
            if (next !== root.degraded) {
              root.degraded = next;
              Quickshell.execDetached(["notify-send",
                next ? "Fleet sentinel degraded" : "Fleet sentinel recovered",
                next ? "Sentinel reports degraded" : "Sentinel reports ok"]);
            }
          };
          req.send();
        }

        horizontalBarPill: Component {
          Row {
            spacing: Theme.spacingXS
            DankIcon {
              name: "shield"
              color: root.tone
              anchors.verticalCenter: parent.verticalCenter
            }
            StyledText {
              text: root.degraded ? "degraded" : "ok"
              color: root.tone
            }
          }
        }
      }
    '';

    home.sessionVariables = {
      QT_STYLE_OVERRIDE = "kvantum";
      TERMINAL = "kitty";
    };

    programs.niri.settings = {
      hotkey-overlay.skip-at-startup = true;
      environment."NIXOS_OZONE_WL" = "1";
      environment."TERMINAL" = "kitty";
      input.focus-follows-mouse.enable = true;
      input.warp-mouse-to-focus.enable = true;
      layout.focus-ring.enable = false;
      layout.border = {};

      # swayidle manages DPMS via niri IPC (compositor owns the DRM lease).
      # No root-level /sys writes — niri handles monitor power natively.
      spawn-at-startup = [
        {
          command = [
            "${pkgs.swayidle}/bin/swayidle"
            "-w"
            "timeout"
            "600"
            "${pkgs.niri}/bin/niri msg action power-off-monitors"
            "resume"
            "${pkgs.niri}/bin/niri msg action power-on-monitors"
          ];
        }
        # Fallback symlink: if niri binds to wayland-1 (e.g. after greetd autologin),
        # symlink wayland-0 to wayland-1 so SSH sessions or tools defaulting to
        # wayland-0 connect without error.
        {
          command = [
            "${pkgs.bash}/bin/bash"
            "-c"
            ''
              if [ -n "$WAYLAND_DISPLAY" ] && [ "$WAYLAND_DISPLAY" != "wayland-0" ] && [ -n "$XDG_RUNTIME_DIR" ]; then
                if [ ! -e "$XDG_RUNTIME_DIR/wayland-0" ]; then
                  ln -sf "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" "$XDG_RUNTIME_DIR/wayland-0"
                fi
              fi
            ''
          ];
        }
        # Tie the compositor to the systemd user manager — the two facts that make
        # `graphical-session.target` real (it is declared nowhere else in this repo).
        # Importing the environment gives session units the compositor's
        # WAYLAND_DISPLAY; starting the target pulls in the units that declare
        # `WantedBy=graphical-session.target` (cliphist, wl-clip-persist,
        # tailscale-systray). Without this they are only ever started by
        # home-manager activation, which is not a session.
        {
          command = [
            "${pkgs.systemd}/bin/systemctl"
            "--user"
            "import-environment"
            "WAYLAND_DISPLAY"
          ];
        }
        {
          command = [
            "${pkgs.systemd}/bin/systemctl"
            "--user"
            "start"
            "graphical-session.target"
          ];
        }
        {
          command = [
            "${bountystashWallpaper}/bin/bountystash-wallpaper"
          ];
        }
      ];
      window-rules = [
        {
          geometry-corner-radius = let
            r = 12.0;
          in {
            top-left = r;
            top-right = r;
            bottom-left = r;
            bottom-right = r;
          };
          clip-to-geometry = true;
        }
        {
          # GTK portal only — the KDE portal is not installed any more.
          matches = [
            {app-id = "xdg-desktop-portal-gtk";}
            {app-id = "org.freedesktop.impl.portal.desktop.gtk";}
          ];
          border.enable = false;
          open-floating = true;
          default-column-width.proportion = 0.5;
          default-window-height.proportion = 0.8;
        }
        {
          matches = [
            {
              app-id = "menu.kando.Kando";
              title = "^Kando Menu$";
            }
          ];
          open-floating = true;
          border.enable = false;
          shadow.enable = false;
          # `relative-to` has no module default (niri itself defaults to
          # top-left), so omitting it fails the eval with "accessed but has no
          # value defined" on niri 26.04. Spelling it out keeps the behaviour.
          default-floating-position = {
            x = 0;
            y = 0;
            relative-to = "top-left";
          };
        }
        {
          matches = [
            {
              app-id = "menu.kando.Kando";
              title = "^Kando Settings$";
            }
          ];
          open-floating = true;
        }
      ];
      binds = {
        "Mod+Print".action.screenshot-screen = {
          show-pointer = false;
        };
        "Mod+A".action.spawn = "fuzzel";
        "Mod+T".action.spawn-sh = "kitty -- tmux";
        "Mod+Shift+Return".action.spawn-sh = "kitty -- tmux";
        "Mod+Shift+W".action.spawn = [
          "${bountystashWallpaper}/bin/bountystash-wallpaper"
          "--next"
        ];
        "Mod+Y".action.spawn = [
          "dms"
          "ipc"
          "tmux"
          "toggle"
        ];
        "Mod+P".action.spawn = [
          "dms"
          "ipc"
          "notepad"
          "toggle"
        ];
        "Mod+V".action.spawn = [
          "dms"
          "ipc"
          "clipboard"
          "toggle"
        ];
        "Mod+Space".action.spawn = [
          "dms"
          "ipc"
          "spotlight-bar"
          "toggle"
        ];
        "Mod+N".action.spawn = [
          "dms"
          "ipc"
          "spotlight"
          "toggle"
        ];
        "Mod+M".action.spawn = [
          "dms"
          "ipc"
          "settings"
          "toggle"
        ];
        "Mod+Shift+Slash".action.spawn = [
          "dms"
          "ipc"
          "call"
          "keybinds"
          "toggle"
          "niri"
        ];

        "Mod+Z".action.spawn = "zen-beta";
        "Mod+C".action.spawn-sh = "tmux display-popup task";
        # Kando radial menu trigger (repeat = false prevents key-repeat avalanche)
        "Mod+B".action.spawn-sh = "kando -m 'Kando Menu'";
        "Mod+B".repeat = false;
        # Freebuff mainframe terminal on frieren (fleet AI coding session)
        "Mod+Shift+B".action.spawn = "freebuff-terminal";

        "Mod+W".action.toggle-window-floating = [];
        "Mod+E".action.switch-focus-between-floating-and-tiling = [];
        "Mod+BracketLeft".action.consume-or-expel-window-left = [];
        "Mod+BracketRight".action.consume-or-expel-window-right = [];

        "Mod+Return".action.toggle-overview = [];
        "Ctrl+Space".action.spawn-sh = "kando -m 'Kando Menu'";
        "Ctrl+Space".repeat = false;
        "Mod+MouseMiddle".action.spawn-sh = "kando -m 'Kando Menu'";

        "Mod+H".action.focus-column-left = [];
        "Mod+J".action.focus-workspace-down = [];
        "Mod+K".action.focus-workspace-up = [];
        "Mod+L".action.focus-column-right = [];

        "Mod+Shift+H".action.focus-monitor-left = [];
        "Mod+Shift+J".action.focus-workspace-down = [];
        "Mod+Shift+K".action.focus-workspace-up = [];
        "Mod+Shift+L".action.focus-monitor-right = [];

        "Mod+Ctrl+H".action.move-column-left = [];
        "Mod+Ctrl+J".action.move-column-to-workspace-down = [];
        "Mod+Ctrl+K".action.move-column-to-workspace-up = [];
        "Mod+Ctrl+L".action.move-column-right = [];

        "Mod+Ctrl+Shift+H".action.move-column-to-monitor-left = [];
        "Mod+Ctrl+Shift+J".action.move-column-to-workspace-down = [];
        "Mod+Ctrl+Shift+K".action.move-column-to-workspace-up = [];
        "Mod+Ctrl+Shift+L".action.move-column-to-monitor-right = [];

        "Mod+Q".action.close-window = [];
        "Mod+Q".repeat = false;
        "Mod+F".action.maximize-column = [];
        "Mod+Shift+F".action.fullscreen-window = [];
        "Mod+R".action.switch-preset-column-width = [];
        "Mod+Shift+R".action.switch-preset-window-height = [];
        "Mod+U".action.focus-monitor-previous = [];
        "Mod+I".action.focus-workspace-previous = [];
        "Mod+S".action.screenshot = [];
        "Mod+WheelScrollDown".action.focus-workspace-down = [];
        "Mod+WheelScrollUp".action.focus-workspace-up = [];
        "Mod+Ctrl+WheelScrollDown".action.move-column-to-workspace-down = [];
        "Mod+Ctrl+WheelScrollUp".action.move-column-to-workspace-up = [];

        "Mod+WheelScrollDown".cooldown-ms = 150;
        "Mod+WheelScrollUp".cooldown-ms = 150;
        "Mod+Ctrl+WheelScrollDown".cooldown-ms = 150;
        "Mod+Ctrl+WheelScrollUp".cooldown-ms = 150;

        "Mod+0".action.focus-workspace-previous = [];
        "Mod+1".action.focus-workspace = 1;
        "Mod+2".action.focus-workspace = 2;
        "Mod+3".action.focus-workspace = 3;
        "Mod+4".action.focus-workspace = 4;
        "Mod+5".action.focus-workspace = 5;
        "Mod+6".action.focus-workspace = 6;
        "Mod+7".action.focus-workspace = 7;
        "Mod+8".action.focus-workspace = 8;
        "Mod+9".action.focus-workspace = 9;

        "Mod+Ctrl+1".action.move-column-to-workspace = 1;
        "Mod+Ctrl+2".action.move-column-to-workspace = 2;
        "Mod+Ctrl+3".action.move-column-to-workspace = 3;
        "Mod+Ctrl+4".action.move-column-to-workspace = 4;
        "Mod+Ctrl+5".action.move-column-to-workspace = 5;
        "Mod+Ctrl+6".action.move-column-to-workspace = 6;
        "Mod+Ctrl+7".action.move-column-to-workspace = 7;
        "Mod+Ctrl+8".action.move-column-to-workspace = 8;
        "Mod+Ctrl+9".action.move-column-to-workspace = 9;

        # fn-key combos: HP emits XF86 events nothing else consumes
        # (niri has no default handling; DMS keybinds are disabled).
        "XF86AudioRaiseVolume".action.spawn-sh = "wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+";
        "XF86AudioLowerVolume".action.spawn-sh = "wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%-";
        "XF86AudioMute".action.spawn-sh = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
        "XF86AudioMicMute".action.spawn-sh = "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
        "XF86MonBrightnessUp".action.spawn-sh = "brightnessctl set +5%";
        "XF86MonBrightnessDown".action.spawn-sh = "brightnessctl set 5%-";
        "XF86AudioPlay".action.spawn = [
          "playerctl"
          "play-pause"
        ];
        "XF86AudioStop".action.spawn = [
          "playerctl"
          "stop"
        ];
        "XF86AudioNext".action.spawn = [
          "playerctl"
          "next"
        ];
        "XF86AudioPrev".action.spawn = [
          "playerctl"
          "previous"
        ];
      };
    };

    programs.dank-material-shell = {
      enable = true;
      enableSystemMonitoring = false;
      enableVPN = false;
      enableDynamicTheming = false;
      enableAudioWavelength = false;
      enableCalendarEvents = false;
      niri = {
        enableKeybinds = false;
        enableSpawn = true;
        includes = {
          enable = true;
          override = true;
          originalFileName = "hm";
          filesToInclude = [
            "alttab"
            "binds"
            "colors"
            "layout"
            "outputs"
            "wpblur"
          ];
        };
      };
      systemd.enable = false;
      # Don't manage settings.json — let DMS write its own at runtime
      settings = {};
    };

    home.packages = with pkgs; [
      bountystashWallpaper
      xwayland-satellite
      swaybg
      kando
      catppuccin-kde
      catppuccin-kvantum
    ];
  }

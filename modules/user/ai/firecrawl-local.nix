# Shared loopback Firecrawl Local package and user service.
#
# One implementation owner for the small Rust scraper used by Hermes and
# ZeroClaw. The server stays on loopback; cloud handoff is off by default, so
# pages are fetched and cleaned locally rather than sent to Firecrawl Cloud.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.firecrawl-local;

  # Pinned from llm-agents.nix (cache.numtide.com served), not a local
  # buildRustPackage. withChromium = false keeps the Chromium closure out of
  # small hosts; firecrawlChrome below resolves it on demand instead.
  firecrawlLocal = pkgs.llm-agents.firecrawl-local.override {withChromium = false;};

  # Resolve a chromium closure without baking a second browser into small-host
  # generations. agent-browser's pinned chromium wins when present; otherwise
  # the pinned nixpkgs chromium is substituted and GC-rooted on demand.
  firecrawlChrome = pkgs.writeShellApplication {
    name = "firecrawl-chrome";
    runtimeInputs = with pkgs; [
      binutils
      coreutils
      gnugrep
      nix
    ];
    text = ''
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/firecrawl-local"
      root="$state/chrome"
      if [ -x "$root/bin/chromium" ]; then
        exec "$root/bin/chromium" "$@"
      fi
      mkdir -p "$state"
      chrome=""
      if agent="$(command -v agent-browser)"; then
        chrome="$(strings "$(readlink -f "$agent")" 2>/dev/null | grep -o '/nix/store/[a-z0-9]*-chromium-[^/]*/bin/chromium' | head -1 || true)"
      fi
      if [ -z "$chrome" ] || [ ! -x "$chrome" ]; then
        out="$(nix build --no-link --print-out-paths --impure --expr \
          "(builtins.getFlake \"$HOME/Documents/nixconfig\").inputs.nixpkgs.legacyPackages.x86_64-linux.chromium" 2>/dev/null || true)"
        [ -n "$out" ] && chrome="$out/bin/chromium"
      fi
      [ -n "$chrome" ] && [ -x "$chrome" ] || {
        echo "firecrawl-chrome: no chromium on this machine" >&2
        exit 127
      }
      nix-store --add-root "$root" -r "$(dirname "$(dirname "$chrome")")" >/dev/null
      exec "$chrome" "$@"
    '';
  };
in {
  options.programs.firecrawl-local = {
    enable = lib.mkEnableOption "the loopback firecrawl-local API service";

    port = lib.mkOption {
      type = lib.types.port;
      default = 3002;
      description = "Loopback port for the Firecrawl-compatible API.";
    };

    browser = lib.mkOption {
      type = lib.types.enum ["auto" "never" "always"];
      default = "auto";
      description = "When Firecrawl Local may use Chromium for JavaScript-heavy pages.";
    };

    cloud = lib.mkOption {
      type = lib.types.enum ["off" "search" "auto"];
      default = "off";
      description = "Firecrawl Cloud handoff mode. `off` keeps fetches local.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "128M";
      description = "Optional systemd memory ceiling for the user service.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    home.packages = [
      firecrawlLocal
      firecrawlChrome
    ];

    # Remove only hand-placed pre-Nix copies; store symlinks belong to Home
    # Manager and are left alone.
    home.activation.firecrawlLocalCleanup = lib.hm.dag.entryBefore ["checkLinkTargets"] ''
      for f in \
        "$HOME/.config/systemd/user/firecrawl-local.service" \
        "$HOME/.config/systemd/user/default.target.wants/firecrawl-local.service" \
        "$HOME/.local/bin/firecrawl-local" \
        "$HOME/.local/bin/firecrawl-chrome"; do
        if [ -e "$f" ]; then
          target="$(readlink "$f" 2>/dev/null || true)"
          case "$target" in
            /nix/store/*) : ;;
            *) run rm -f "$f" ;;
          esac
        fi
      done
    '';

    systemd.user.services.firecrawl-local = {
      Unit = {
        Description = "firecrawl-local loopback web extraction API";
        After = ["network-online.target"];
        Wants = ["network-online.target"];
        StartLimitIntervalSec = 0;
      };
      Service =
        {
          Type = "simple";
          ExecStart = "${firecrawlLocal}/bin/firecrawl-local serve --port ${toString cfg.port}";
          Environment = [
            "FIRECRAWL_CLOUD=${cfg.cloud}"
            "FIRECRAWL_LOCAL_BROWSER=${cfg.browser}"
            "FIRECRAWL_CHROME_PATH=${firecrawlChrome}/bin/firecrawl-chrome"
          ];
          Restart = "always";
          RestartSec = 2;
          StandardOutput = "journal";
          StandardError = "journal";
          NoNewPrivileges = true;
          PrivateTmp = true;
        }
        // lib.optionalAttrs (cfg.memoryMax != null) {
          MemoryMax = cfg.memoryMax;
        };
      Install.WantedBy = ["default.target"];
    };
  };
}

# `profiles.ai`: which AI tooling a host gets, declared once.
{
  self,
  lib,
  pkgs,
  config,
  osConfig ? {},
  # Per-host leaf list (`hmAi` in flake/host-inventory.nix). Same rule as
  # user.base: the default reads the constants file, never the `user` module
  # arg — `imports` may not force `config`.
  hmAiFeatures ? (import self.modules."global.user").hmAiFeatures,
  ...
}: let
  hostName = osConfig.networking.hostName or (config.networking.hostName or "");

  # Which hosts get the heavy multi-agent suite is a trait a host DECLARES in
  # inventory.toml (`ai-full`), not a list of names kept here: two workstations and
  # the mainframe had to be remembered in three different modules. A host promoted
  # to full tooling now states it once, next to the hardware that justifies it.
  invHost =
    if hostName != ""
    then (osConfig.fleet.inventory.hosts.${hostName} or (config.fleet.inventory.hosts.${hostName} or null))
    else null;
  traits =
    if invHost == null
    then []
    else (invHost.software.traits or []);
  defaultTier =
    if builtins.elem "ai-full" traits
    then "full"
    else "light";

  # Memory layer — the accepted note: task ops:notes:show ID=memory-architecture.
  memoryTools = [
    pkgs.llm-agents.qmd # local hybrid markdown/code search — the wiki layer
    pkgs.llm-agents.ai-memory # persistent cross-agent memory — scratch, never authority
    pkgs.llm-agents.toon # TOON format tooling
  ];

  agentTools = [
    pkgs.llm-agents.agent-browser # headless Chrome automation CLI (bundles Chromium ~700MB)
  ];

  piModels = pkgs.writeText "pi-models.json" (builtins.toJSON {
    providers.eisen = {
      baseUrl = "http://eisen.lan/v1";
      api = "openai-completions";
      apiKey = "local";
      models = [{id = "qwen3.6-35b-a3b";} {id = "qwen";}];
    };
  });
  piEisen = pkgs.writeShellScriptBin "pi-eisen" ''
    set -eu
    base="''${PI_EISEN_BASE:-http://eisen.lan/v1}"
    probe() { ${pkgs.curl}/bin/curl -fsS --max-time 1 -o /dev/null "$base/models" 2>/dev/null; }
    if ! probe; then
      if [ -n "''${PI_EISEN_NO_WAKE:-}" ]; then
        echo "pi-eisen: eisen is not answering and PI_EISEN_NO_WAKE is set" >&2
        exit 1
      fi
      task -s infra:wol:eisen >&2 || { echo "pi-eisen: eisen was not woken (task refused or failed); an agent stops here and asks the operator" >&2; exit 1; }
      i=0
      until probe; do
        i=$((i + 1))
        if [ "$i" -ge 60 ]; then
          echo "pi-eisen: eisen did not answer after 120s (Steam guard or cold boot)" >&2
          exit 1
        fi
        sleep 2
      done
    fi
    ${pkgs.curl}/bin/curl -fsS --max-time 300 -H 'Content-Type: application/json' \
      -d "{\"model\":\"''${PI_EISEN_MODEL:-qwen3.6-35b-a3b}\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":1}" \
      "$base/chat/completions" >/dev/null 2>&1 || true
    export PI_CODING_AGENT_DIR="''${PI_CODING_AGENT_DIR:-$HOME/.config/pi-eisen}"
    if command -v pi >/dev/null 2>&1; then
      exec pi "$@"
    fi
    exec nix run github:earendil-works/pi/v1.3.0 -- "$@"
  '';

  # Leaf-name → module set. Deleted leaves never return as unimported files:
  # modules-dead owns dsh-launcher/reasonix, checks:zed-mcp:chain zed-mcp.
  aiFeatures = {
    a2a-worker = [self.modules."user.ai.a2a-worker"];
    aichat = [self.modules."user.ai.aichat"];
    antigravity-cli = [self.modules."user.ai.antigravity-cli"];
    skills = [self.modules."user.ai.skills"];
    freebuff-remote = [self.modules."user.ai.freebuff-remote"];
    mainframe-remotes = [self.modules."user.ai.mainframe-remotes"];
  };
in {
  # Tiering for AI CLI tooling. There is no `profiles.ai.enable` flag: under
  # the leaf-list model a host's AI surface is its `hmAi`/`hmModules` data —
  # off means the module is not named (containers do exactly that), so the
  # flag only ever held its default true (chain-polish 2026-11-24).
  # "light" keeps closures small on mobile laptops by excluding heavy Chromium-bundled
  # agents (agent-browser), local vector indexers (qmd), and batched runners.
  options.profiles.ai = {
    tier = lib.mkOption {
      type = lib.types.enum ["none" "light" "full"];
      default = defaultTier;
      description = ''
        AI agent tooling tier:
        - "none": disables AI tools entirely.
        - "light": lightweight client tools (antigravity-cli, geminicommit, tgpt, aichat).
                   Excludes heavy agent-browser (700MB Chromium), qmd embeddings, and batched runner daemons.
        - "full": complete fleet agent suite (qmd, agent-browser, ai-memory, toon).
                  Default for frieren, eisen, poseidon.
                  `crush` is retired (free credits exhausted, 2026-11-06) and
                  pdfvision/parallel-cli are slashed (zero callers, pkgs.txt) —
                  none are part of any tier.
      '';
    };
  };

  imports = lib.concatMap (f: aiFeatures.${f} or []) hmAiFeatures;

  config = lib.mkIf (config.profiles.ai.tier != "none") {
    programs.translate-shell = {
      enable = true;
      settings = {
        verbose = true;
        hl = "en";
        tl = [
          "zh"
          "de"
        ];
      };
    };

    # AI agent CLIs from llm-agents.nix (overlay wired in module-sets:
    # pkgs.llm-agents.<name>; numtide cache via flake nixConfig).
    xdg.configFile."pi-eisen/models.json".source = piModels;

    home.packages = with pkgs;
    # Base light tools (installed for both "light" and "full" tiers)
      [
        geminicommit
        tgpt
        piEisen
      ]
      # Heavy agent suite — ONLY installed when tier == "full"
      # Keeps ~2+ GB and bundled Chromium off light mobile clients like aristotle
      ++ lib.optionals (config.profiles.ai.tier == "full") (
        # pkgs.llm-agents.crush — retired 2026-11-06 (free credits exhausted); do
        # not re-add without a paid quota.
        memoryTools ++ agentTools
      );
  };
}

# ZeroClaw as a lightweight always-on Home Manager messaging agent.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.zeroclaw-user;
  tomlFormat = pkgs.formats.toml {};
  configTemplate = tomlFormat.generate "zeroclaw-config.toml" cfg.settings;
  tmuxSocket = "${cfg.dataDir}/runtime/agent-tmux.sock";
  xsCurlHome = "${cfg.dataDir}/curl-home";
  fleetWorkerSkill = pkgs.writeText "fleet-worker-plane-SKILL.md" ''
    ---
    name: fleet-worker-plane
    description: Use when ZeroClaw must acquire a CLI tool, run shell work, inspect the canonical nixconfig checkout, or drive a worker pane on lumi. Covers the dedicated agent tmux socket, memory limits, Nix-based tool acquisition, and xs turn logging. Never use it to touch the operator's default tmux server or another agent's pane.
    version: "0.1.0"
    ---

    # Fleet worker plane

    Lumi has about 1 GiB RAM. Do not compile Nix packages locally, do not use
    Debian package managers, and do not run more than one substantial worker at
    a time. Use the canonical checkout at `${cfg.repoDir}`. The older
    `/home/devji/nixconfig` path is a snapshot without `.git`, never a source
    of truth.

    ## Acquiring tools

    Prefer ephemeral Nix invocations:

    ```sh
    nix run nixpkgs#ripgrep -- --version
    nix shell nixpkgs#ripgrep -c rg --version
    ```

    Do not use `nix profile install` for a one-off tool. If Nix starts building
    rather than substituting, stop that lane and treat the work as too heavy for
    lumi. Keep tool output inside the workspace or the canonical checkout.

    ## Worker panes

    The only tmux server ZeroClaw may drive is the dedicated agent server at:

    ```sh
    ${tmuxSocket}
    ```

    Never use `/tmp/tmux-*`, the `devin` pane, or a human's shell. Read state
    before typing:

    ```sh
    tmux -S ${tmuxSocket} list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{window_name} #{pane_current_command}'
    tmux -S ${tmuxSocket} capture-pane -p -t agent-workers:shell | tail -40
    ```

    The initial shell target is `agent-workers:shell`. Create extra lanes only
    with `agent-` names, never numeric names, then cap the pane's systemd scope
    before sending work. tmux 3.8 moves panes out of the service cgroup into
    `tmux-spawn-*.scope`, so the service's own `MemoryMax` does not constrain
    pane workloads until this helper runs:

    ```sh
    tmux -S ${tmuxSocket} new-window -t agent-workers -n agent-example -c ${cfg.repoDir}
    zeroclaw-agent-tmux-cap agent-workers:agent-example 192M 50%
    ```

    For non-interactive work, prefer a memory-capped transient job over typing
    the workload directly into a pane:

    ```sh
    zeroclaw-agent-run example 192M /bin/sh -c 'cd ${cfg.repoDir} && git status --short'
    systemctl --user status agent-job-example.service
    journalctl --user -u agent-job-example.service -n 50 --no-pager
    ```

    For an interactive shell lane, send one complete command and require an exit sentinel:

    ```sh
    tmux -S ${tmuxSocket} send-keys -t agent-workers:shell 'cd ${cfg.repoDir} && git status --short; rc=$?; echo __ZC_EXIT:$rc' Enter
    ```

    A visible command is not completion. Completion is a fresh `__ZC_EXIT:<n>`
    line, a systemd unit result, or a verified artifact. Do not send Escape or
    Ctrl-C to a busy pane. If the pane is a TUI rather than a shell, treat it as
    occupied unless its own prompt is clearly idle.

    ## Web access

    Use the built-in `web_search_tool` for search and `web_fetch` for a known
    URL. They are the approved network tools; shell `curl` is only for a narrow
    API or file-transfer case those tools cannot express, and it is not a way
    around approval policy. Lumi uses the keyless Keenable provider because
    DuckDuckGo rate-limits this shared NAT address.

    ## Heavy work: route to clanker

    Treat work as too heavy for lumi when it would compile a Nix package,
    evaluate or build a whole host closure, install a large toolchain, drive a
    browser, or use more than about 128 MiB of worker memory. Do not start that
    work locally. Use clanker, the 4 vCPU / 8 GiB InstaBox offload machine:

    ```sh
    cd ${cfg.repoDir}
    task clanker:status
    task clanker:run -- 'make heavy-target'
    task clanker:devshell -- ./templates/agent-shell#default 'agent-browser --version'
    task clanker:nix -- 'hostChecks.x86_64-linux.lumi' --wait
    task clanker:closure -- 'homeConfigurations.lumi.activationPackage'
    ```

    `clanker:run` is the generic checkout handoff. `clanker:devshell` is the
    Codespaces-shaped environment handoff: the committed tree crosses to the
    box and the command runs inside the named flake shell. `clanker:closure` is
    the Nix store handoff: clanker builds the substantial closure and lumi
    imports finished store paths. Nix builds and devshells use clanker's
    `/data/nix-overlay` container store, so large toolchains do not consume the
    box's small root filesystem. Job control and file transfer use the InstaBox
    HTTP API, so the broken SSH gateway is not on the critical path.
    `clanker:ssh` and `clanker:forward` are optional interactive conveniences,
    not prerequisites.

    Clanker builds the committed tree, including initialized submodule content.
    Commit first or the box builds yesterday. No cache-write credential belongs
    on clanker. A heavy job is complete only when `task clanker:wait` returns
    the remote status and the result artifact or imported store path has been
    verified locally.

    ## Shared repository work

    Before editing shared files, use the xs log. On lumi, export the curl
    resolution shim first because Tailscale DNS is disabled:

    ```sh
    export CURL_HOME=${xsCurlHome}
    cd ${cfg.repoDir}
    task agents:xs:list SUBJECT=nixconfig:<task-id> CLAIM='<path>'
    ```

    Post `in_progress` before editing and `done` after verification. Do not use
    handoff files as a queue.
  '';
  fleetWebSearchSkill = pkgs.writeText "fleet-web-search-SKILL.toml" ''
    [skill]
    name = "fleet_web_search"
    description = "Keyless public web search through FreeSerp for current public information. Never send secrets, credentials, private files, or personal data as a query."
    version = "0.1.0"
    prompts = ["""
    Use `fleet_web_search__web_search` when the user asks for current or public web information. It calls a keyless public GET endpoint, so treat the query as public. For a known URL, prefer the built-in `web_fetch` tool when it is available. Do not use shell `curl` merely to bypass tool approval.
    """]

    [[tools]]
    name = "web_search"
    description = "Search the public web with the keyless FreeSerp index. Returns JSON search results. Use only public, non-sensitive queries."
    kind = "http"
    command = "https://freeserp.ai/api.php?index=web&q={{query}}&size=5"
    args = { query = "Public web search query" }
  '';
  xsCurlrc = pkgs.writeText "zeroclaw-xs-curlrc" ''
    resolve = "delphi.cloudforest-kardashev.ts.net:8449:100.123.145.53"
  '';
  agentTmuxCap = pkgs.writeShellScriptBin "zeroclaw-agent-tmux-cap" ''
    set -eu

    target="''${1:-agent-workers:shell}"
    memory="''${2:-${cfg.workerTmux.memoryMax}}"
    cpu="''${3:-${cfg.workerTmux.cpuQuota}}"

    case "$target" in
      agent-*:* | agent-*.* | agent-*) ;;
      *)
        echo "zeroclaw-agent-tmux-cap: target must use an agent-* name" >&2
        exit 2
        ;;
    esac
    case "$memory" in
      "" | *[!A-Za-z0-9.%]*)
        echo "zeroclaw-agent-tmux-cap: unsafe memory value: $memory" >&2
        exit 2
        ;;
    esac
    case "$cpu" in
      "" | *[!A-Za-z0-9.%]*)
        echo "zeroclaw-agent-tmux-cap: unsafe CPU value: $cpu" >&2
        exit 2
        ;;
    esac

    pane_pid=""
    unit=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      pane_pid="$(${pkgs.tmux}/bin/tmux -S ${lib.escapeShellArg tmuxSocket} display-message -p -t "$target" '#{pane_pid}' 2>/dev/null || true)"
      case "$pane_pid" in
        "" | *[!0-9]*) ;;
        *)
          unit="$(sed -n 's|^.*/\(tmux-spawn-[^/]*\.scope\)$|\1|p' "/proc/$pane_pid/cgroup" 2>/dev/null | head -n 1)"
          ;;
      esac
      [ -n "$unit" ] && break
      ${pkgs.coreutils}/bin/sleep 0.1
    done

    if [ -z "$unit" ]; then
      echo "zeroclaw-agent-tmux-cap: no tmux-spawn scope for $target" >&2
      exit 1
    fi

    systemctl --user set-property "$unit" MemoryMax="$memory" CPUQuota="$cpu"
    printf '%s\n' "$unit"
  '';
  agentRun = pkgs.writeShellScriptBin "zeroclaw-agent-run" ''
    set -eu

    if [ "$#" -lt 3 ]; then
      echo "usage: zeroclaw-agent-run NAME MEMORY COMMAND [ARGS...]" >&2
      exit 2
    fi

    name="$1"
    memory="$2"
    shift 2

    case "$name" in
      "" | *[!A-Za-z0-9-]*)
        echo "zeroclaw-agent-run: NAME may contain only letters, digits and '-'" >&2
        exit 2
        ;;
    esac
    case "$memory" in
      "" | *[!A-Za-z0-9.%]*)
        echo "zeroclaw-agent-run: unsafe memory value: $memory" >&2
        exit 2
        ;;
    esac

    exec systemd-run --user \
      --unit="agent-job-$name" \
      --collect \
      --description="ZeroClaw worker $name" \
      -p MemoryMax="$memory" \
      -p CPUQuota=${cfg.workerTmux.cpuQuota} \
      "$@"
  '';
  agentTmuxStart = pkgs.writeShellScript "agent-tmux-start" ''
    set -eu

    mkdir -p ${lib.escapeShellArg cfg.dataDir}/runtime \
      ${lib.escapeShellArg cfg.workspace} \
      ${lib.escapeShellArg cfg.dataDir}/cache \
      ${lib.escapeShellArg cfg.dataDir}/state
    chmod 700 ${lib.escapeShellArg cfg.dataDir}/runtime \
      ${lib.escapeShellArg cfg.workspace} \
      ${lib.escapeShellArg cfg.dataDir}/cache \
      ${lib.escapeShellArg cfg.dataDir}/state

    if ${pkgs.tmux}/bin/tmux -S ${lib.escapeShellArg tmuxSocket} has-session -t agent-workers 2>/dev/null; then
      exit 0
    fi

    ${pkgs.tmux}/bin/tmux -S ${lib.escapeShellArg tmuxSocket} \
      new-session -d -s agent-workers -n shell -c ${lib.escapeShellArg cfg.workspace}
    ${pkgs.tmux}/bin/tmux -S ${lib.escapeShellArg tmuxSocket} \
      set-option -t agent-workers remain-on-exit on
  '';
  agentTmuxStop = pkgs.writeShellScript "agent-tmux-stop" ''
    set -eu
    if [ -S ${lib.escapeShellArg tmuxSocket} ]; then
      ${pkgs.tmux}/bin/tmux -S ${lib.escapeShellArg tmuxSocket} kill-server
    fi
  '';
  loadEnv = lib.optionalString (cfg.envFile != null) ''
    if [ -f ${lib.escapeShellArg cfg.envFile} ]; then
      . ${lib.escapeShellArg cfg.envFile}
    fi
  '';
  startScript = pkgs.writeShellScript "zeroclaw-user-start" ''
    set -eu

    mkdir -p ${lib.escapeShellArg cfg.dataDir} ${lib.escapeShellArg cfg.workspace}
    chmod 700 ${lib.escapeShellArg cfg.dataDir} ${lib.escapeShellArg cfg.workspace}

    ${loadEnv}

    : "''${INFRON_API_KEY:?INFRON_API_KEY is missing}"
    : "''${ZEROCLAW_TELEGRAM_BOT_TOKEN:?ZEROCLAW_TELEGRAM_BOT_TOKEN is missing}"

    cp ${configTemplate} ${lib.escapeShellArg cfg.dataDir}/config.toml
    chmod 600 ${lib.escapeShellArg cfg.dataDir}/config.toml

    exec ${pkgs.coreutils}/bin/env -i \
      HOME="$HOME" \
      USER="''${USER:-devji}" \
      SHELL=/bin/bash \
      PATH="$PATH" \
      TERM=xterm-256color \
      XDG_CACHE_HOME=${lib.escapeShellArg cfg.dataDir}/cache \
      XDG_STATE_HOME=${lib.escapeShellArg cfg.dataDir}/state \
      CURL_HOME=${lib.escapeShellArg xsCurlHome} \
      ZEROCLAW_providers__models__custom__infron__api_key="$INFRON_API_KEY" \
      ZEROCLAW_providers__models__custom__infronretry__api_key="$INFRON_API_KEY" \
      ZEROCLAW_providers__models__custom__crow__api_key="''${CROWLLM_API_KEY:-}" \
      ZEROCLAW_providers__models__custom__sail__api_key="''${SAIL_API_KEY:-}" \
      ZEROCLAW_providers__models__custom__nvidia__api_key="''${NVIDIA_API_KEY:-}" \
      ZEROCLAW_providers__models__custom__openrouter__api_key="''${OPENROUTER_API_KEY:-}" \
      ZEROCLAW_channels__telegram__home__bot_token="$ZEROCLAW_TELEGRAM_BOT_TOKEN" \
      ${cfg.package}/bin/zeroclaw --config-dir ${lib.escapeShellArg cfg.dataDir} channel start
  '';
in {
  options.programs.zeroclaw-user = {
    enable = lib.mkEnableOption "the ZeroClaw messaging agent daemon";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.llm-agents.zeroclaw;
      description = "ZeroClaw package to run.";
    };

    envFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Dotenv file containing the provider keys and ZEROCLAW_TELEGRAM_BOT_TOKEN.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.zeroclaw";
      description = "ZeroClaw config and state directory.";
    };

    workspace = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.zeroclaw/workspace";
      description = "Workspace the agent is constrained to.";
    };

    repoDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/Documents/nixconfig";
      description = "Canonical nixconfig checkout the agent may inspect and edit through supervised worker lanes.";
    };

    workerTmux = {
      enable = lib.mkEnableOption "the dedicated memory-capped agent tmux worker server" // {
        default = true;
      };

      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "256M";
        description = "systemd memory ceiling for the dedicated agent tmux server and its panes.";
      };

      cpuQuota = lib.mkOption {
        type = lib.types.str;
        default = "50%";
        description = "systemd CPU quota for the dedicated agent tmux server and its panes.";
      };
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "160M";
      description = "systemd memory ceiling for the daemon.";
    };

    telegramAllowedUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Telegram numeric user IDs allowed to talk to the bot.";
    };

    settings = lib.mkOption {
      inherit (tomlFormat) type;
      default = {
        schema_version = 4;

        providers.models = {
          custom.infron = {
            uri = "https://llm.onerouter.pro/v1";
            model = "qwen/qwen3.8-27b:free";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
            fallback = [
              "custom.nvidia"
              "custom.openrouter"
              "custom.crow"
              "custom.infronretry"
              "custom.apisfree"
              "custom.sail"
            ];
          };
          custom.nvidia = {
            uri = "https://integrate.api.nvidia.com/v1";
            model = "nvidia/nemotron-3.5-super-vl-120b-a12b";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
          custom.openrouter = {
            uri = "https://openrouter.ai/api/v1";
            model = "baidu/ernie-5.5-flash-preview:free";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
          custom.crow = {
            uri = "https://crowllm.com/v1";
            model = "nemotron-3-ultra-550b-a55b-uncensored:free";
            fallback_models = [
              "crow-roleplay:free"
              "laguna-xs-2.1-uncensored:free"
            ];
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
          custom.infronretry = {
            uri = "https://llm.onerouter.pro/v1";
            model = "qwen/qwen3.8-27b:free";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
          custom.apisfree = {
            uri = "https://api.apisfreellm.com/v1";
            model = "free-ai";
            api_key = "free";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
          custom.sail = {
            uri = "https://api.sailresearch.com/v1";
            model = "deepseek-ai/DeepSeek-V4.1-Flash-1017";
            timeout_secs = 180;
            context_window = 8192;
            native_tools = false;
          };
        };

        agents.primary = {
          model_provider = "custom.infron";
          runtime_profile = "lumi";
          risk_profile = "supervised";
          channels = ["telegram.home"];
          skill_bundles = ["fleet"];
          workspace = {
            path = cfg.workspace;
            unrestricted_filesystem = false;
          };
        };

        runtime_profiles.lumi = {
          agentic = true;
          compact_context = true;
          prompt_injection_mode = "compact";
          strict_tool_parsing = false;
          max_tool_iterations = 4;
          max_actions_per_hour = 20;
          max_cost_per_day_cents = 25;
          shell_timeout_secs = 20;
          max_delegation_depth = 1;
          delegation_timeout_secs = 60;
          agentic_timeout_secs = 120;
          max_history_messages = 20;
          max_context_tokens = 8000;
          parallel_tools = false;
          max_system_prompt_chars = 16000;
          max_tool_result_chars = 4000;
          keep_tool_context_turns = 1;
          memory_recall_limit = 3;
        };

        risk_profiles.supervised = {
          level = "supervised";
          workspace_only = true;
          require_approval_for_medium_risk = true;
          block_high_risk_commands = true;
          allowed_roots = [cfg.repoDir];
          shell_env_passthrough = ["XDG_CACHE_HOME" "XDG_STATE_HOME" "CURL_HOME"];
          auto_approve = [
            "file_read"
            "memory_recall"
            "web_search_tool"
            "web_fetch"
            "calculator"
            "glob_search"
            "content_search"
            "image_info"
            "weather"
            "tool_search"
            "browser_open"
            "fleet_web_search__web_search"
          ];
          allowed_commands = [
            "zeroclaw-agent-run"
            "zeroclaw-agent-tmux-cap"
            "git"
            "nix"
            "tmux"
            "task"
            "systemd-run"
            "systemctl"
            "journalctl"
            "curl"
            "jq"
            "yq"
            "toon"
            "ls"
            "cat"
            "grep"
            "find"
            "echo"
            "pwd"
            "wc"
            "head"
            "tail"
            "date"
            "df"
            "du"
            "uname"
            "uptime"
            "hostname"
            "free"
            "python"
            "python3"
            "pip"
            "node"
            "npm"
            "cargo"
            "mkdir"
            "cp"
            "mv"
            "touch"
            "sed"
            "awk"
            "tar"
            "install"
            "timeout"
          ];
        };

        skill_bundles.fleet = {};

        web_search = {
          enabled = true;
          search_provider = "keenable";
          max_results = 5;
          timeout_secs = 15;
        };

        memory = {
          backend = "sqlite.default";
          search_mode = "bm25";
        };

        storage.sqlite.default = {
          open_timeout_secs = 30;
        };

        channels.telegram.home = {
          enabled = true;
        };

        peer_groups.telegram_home = {
          channel = "telegram.home";
          external_peers = cfg.telegramAllowedUsers;
        };
      };
      description = "ZeroClaw config.toml as a Nix attrset. Secrets arrive through schema-mirror environment overrides.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [cfg.package agentTmuxCap agentRun];

    home.activation.zeroclawDirectories = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run mkdir -p ${lib.escapeShellArg cfg.dataDir} \
        ${lib.escapeShellArg cfg.workspace} \
        ${lib.escapeShellArg cfg.dataDir}/runtime \
        ${lib.escapeShellArg cfg.dataDir}/cache \
        ${lib.escapeShellArg cfg.dataDir}/state \
        ${lib.escapeShellArg xsCurlHome} \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search
      run chmod 700 ${lib.escapeShellArg cfg.dataDir} \
        ${lib.escapeShellArg cfg.workspace} \
        ${lib.escapeShellArg cfg.dataDir}/runtime \
        ${lib.escapeShellArg cfg.dataDir}/cache \
        ${lib.escapeShellArg cfg.dataDir}/state \
        ${lib.escapeShellArg xsCurlHome}
      run rm -f ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane/SKILL.md
      run install -m 0644 ${fleetWorkerSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane/SKILL.md
      run rm -f ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search/SKILL.toml
      run install -m 0644 ${fleetWebSearchSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search/SKILL.toml
      run rm -f ${lib.escapeShellArg xsCurlHome}/.curlrc
      run install -m 0600 ${xsCurlrc} ${lib.escapeShellArg xsCurlHome}/.curlrc
    '';

    systemd.user.services.zeroclaw = {
      Unit = {
        Description = "ZeroClaw lightweight messaging agent";
        After = ["network-online.target" "sops-nix.service"];
        Wants = ["network-online.target"];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = startScript;
        WorkingDirectory = cfg.dataDir;
        Restart = "always";
        RestartSec = 5;
        MemoryMax = cfg.memoryMax;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        ReadWritePaths = "${cfg.dataDir} ${cfg.repoDir}";
        UMask = "0077";
        StandardOutput = "journal";
        StandardError = "journal";
        Environment = [
          "HOME=${config.home.homeDirectory}"
          "USER=${config.home.username}"
          "PATH=${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
          "XDG_CACHE_HOME=${cfg.dataDir}/cache"
          "XDG_STATE_HOME=${cfg.dataDir}/state"
          "CURL_HOME=${xsCurlHome}"
        ];
      };
      Install.WantedBy = ["default.target"];
    };

    systemd.user.services.agent-tmux = lib.mkIf cfg.workerTmux.enable {
      Unit = {
        Description = "Dedicated memory-capped tmux server for ZeroClaw worker panes";
        After = ["default.target"];
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = agentTmuxStart;
        ExecStartPost = "${agentTmuxCap}/bin/zeroclaw-agent-tmux-cap agent-workers:shell";
        ExecStop = agentTmuxStop;
        MemoryMax = cfg.workerTmux.memoryMax;
        CPUQuota = cfg.workerTmux.cpuQuota;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        ReadWritePaths = "${cfg.dataDir} ${cfg.repoDir}";
        UMask = "0077";
        StandardOutput = "journal";
        StandardError = "journal";
        Environment = [
          "HOME=${config.home.homeDirectory}"
          "USER=${config.home.username}"
          "PATH=${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
          "XDG_CACHE_HOME=${cfg.dataDir}/cache"
          "XDG_STATE_HOME=${cfg.dataDir}/state"
          "CURL_HOME=${xsCurlHome}"
        ];
      };
      Install.WantedBy = ["default.target"];
    };
  };
}

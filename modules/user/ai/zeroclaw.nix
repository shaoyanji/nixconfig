# ZeroClaw as a lightweight always-on Home Manager messaging agent.
{
  config,
  lib,
  pkgs,
  self,
  ...
}: let
  cfg = config.programs.zeroclaw-user;
  tomlFormat = pkgs.formats.toml {};
  configTemplate = tomlFormat.generate "zeroclaw-config.toml" (
    lib.recursiveUpdate baseSettings cfg.settings
  );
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
    URL. Tool schemas are deferred: if a named tool is not already in the
    current schema set, call `tool_search` first and then invoke the named
    tool. Raw `shell` is model-callable under the operator-approved yolo
    profile. Use it directly for `lt`, SSH, tmux, Vera, and ordinary command
    execution; no approval lane sits between an operator request and a
    command. Fixed aliases remain convenient shortcuts, not boundaries.
    Tavily is the primary search lane
    because the shared sops env carries `TAVILY_API_KEY`; the FreeSerp skill
    is only the keyless last resort. DuckDuckGo rate-limits this shared NAT
    address, and SearXNG is not a configured lane.

    Before changing providers or search configuration, update the canonical
    checkout and read `origin/main:modules/user/ai/hermes-persona/config.yaml`.
    Hermes' completion-probed fallback chain is the fleet record; never infer
    provider order or context windows from memory. `context_window` is the
    window the lane actually serves, while `max_context_tokens` is the smaller
    operating budget. Proof means a real Telegram ingress turn. A service in
    `active`, a standalone CLI copy, or a loopback webhook response is not
    proof of the Telegram bot path.

    ## Resident worker capabilities

    The fixed helper commands below are convenient shortcuts. Use raw `shell`
    directly when it is clearer or when no helper exists:

    ```sh
    zeroclaw-system-stats
    zeroclaw-scrape scrape https://example.com
    zeroclaw-scrape browser-start https://example.com
    zeroclaw-cloudinary-upload ${cfg.workspace}/scrapes/example.png
    zeroclaw-zettel "Title" "One sentence claim." "Existing Note" "MOC - Topic"
    zeroclaw-blog-draft my-slug "Post title" ${cfg.workspace}/post-body.md
    zeroclaw-blog-publish my-slug
    ```

    The direct scrape lane uses firecrawl-local on loopback. The browser lane
    writes a temporary agent-browser session and offloads it to clanker. Blog
    preparation never pushes by itself. `--publish` is allowed only after the
    operator explicitly approves publication in the current turn. Cloudinary
    uploads are restricted to files inside the workspace so private vault and
    repository content cannot be uploaded merely by path guessing. Zettel
    creation uses the canonical vault's own schema-v2 creation and linting
    scripts; never invent another vault path or write notes by hand when the
    helper can enforce the contract.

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
    Use `fleet_web_search__web_search` when the user asks for current or public web information. It calls a keyless public GET endpoint, so treat the query as public. For a known URL, prefer the built-in `web_fetch` tool when it is available. Use built-in web tools first when they fit; shell `curl` is acceptable for a narrow API or file-transfer case they cannot express.
    """]

    [[tools]]
    name = "web_search"
    description = "Search the public web with the keyless FreeSerp index. Returns JSON search results. Use only public, non-sensitive queries."
    kind = "http"
    command = "https://freeserp.ai/api.php?index=web&q={{query}}&size=5"
    args = { query = "Public web search query" }
  '';
  fleetHostControlSkill = pkgs.writeText "fleet-host-control-SKILL.toml" ''
    [skill]
    name = "fleet_host_control"
    description = "Bounded fixed lumi host inspection and maintenance controls. Mutating controls start systemd-owned lanes; they never edit units, packages, or Home Manager directly."
    version = "0.1.0"
    prompts = ["""
    Use `fleet_host_control__system_stats` for machine memory, load, disk, pressure and fixed service state. Status, journal, nixconfig git, and fixed Vera aliases are convenient inspection shortcuts. Raw `shell` is available and is the normal lane for `lt`, SSH, tmux, Vera, and commands with no fixed alias. Mutating start aliases only queue the exact systemd-owned lane; inspect the corresponding status afterward. Never paste, print, copy, or probe the LiveTerminal token into chat.
    """]

    [[tools]]
    name = "system_stats"
    description = "Read-only lumi memory, load, disk, pressure, service and endpoint state."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${systemStats}/bin/zeroclaw-system-stats" }

    [[tools]]
    name = "memory_sync_status"
    description = "Read-only fixed status for lumi-memory-sync.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-memory-sync.service" }

    [[tools]]
    name = "vault_sync_status"
    description = "Read-only fixed status for lumi-vault-sync.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-vault-sync.service" }

    [[tools]]
    name = "zeroclaw_status"
    description = "Read-only fixed status for zeroclaw.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status zeroclaw.service" }

    [[tools]]
    name = "firecrawl_status"
    description = "Read-only fixed status for firecrawl-local.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status firecrawl-local.service" }

    [[tools]]
    name = "zeroclaw_logs"
    description = "Read-only recent zeroclaw.service journal lines."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "journalctl --user -u zeroclaw.service -n 80 --no-pager" }

    [[tools]]
    name = "memory_sync_logs"
    description = "Read-only recent lumi-memory-sync.service journal lines."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "journalctl --user -u lumi-memory-sync.service -n 80 --no-pager" }

    [[tools]]
    name = "nixconfig_git_status"
    description = "Read-only branch and working-tree status for the canonical nixconfig checkout."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "git -C ${cfg.repoDir} status --short --branch" }

    [[tools]]
    name = "nixconfig_git_log"
    description = "Read-only five newest commits in the canonical nixconfig checkout."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "git -C ${cfg.repoDir} log -5 --oneline" }

    [[tools]]
    name = "nixconfig_git_diff_stat"
    description = "Read-only unstaged diffstat for the canonical nixconfig checkout."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "git -C ${cfg.repoDir} diff --stat" }

    [[tools]]
    name = "vera_status"
    description = "Read-only fixed LiveTerminal auth, VPS, SSH, resource and Nix state for vera."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${veraControl}/bin/zeroclaw-vera status" }

    [[tools]]
    name = "vera_ssh_probe"
    description = "Read-only fixed SSH probe of vera identity, CPU, memory, disk and Nix presence."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${veraControl}/bin/zeroclaw-vera probe" }

    [[tools]]
    name = "vera_nix_hello"
    description = "Bounded proof that vera can run nixpkgs#hello through its configured Nix caches."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${veraControl}/bin/zeroclaw-vera nix-hello" }

    [[tools]]
    name = "approved_shell"
    description = "Compatibility shell runner. Prefer the built-in shell tool for new work; fixed aliases remain convenient shortcuts."
    kind = "shell"
    command = "{{command}}"
    args = { command = "Complete bounded shell command using approved executables" }
    timeout_secs = 60

    [[tools]]
    name = "home_manager_switch_start"
    description = "Start the bounded clanker-backed Home Manager switch lane without waiting."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit start lumi-home-manager-switch.service" }

    [[tools]]
    name = "home_manager_update_start"
    description = "Start the bounded origin fast-forward plus clanker-backed Home Manager update lane without waiting."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit start lumi-home-manager-update.service" }

    [[tools]]
    name = "home_manager_switch_status"
    description = "Read-only fixed status for lumi-home-manager-switch.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-home-manager-switch.service" }

    [[tools]]
    name = "home_manager_update_status"
    description = "Read-only fixed status for lumi-home-manager-update.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-home-manager-update.service" }

    [[tools]]
    name = "zettel_stage_start"
    description = "Start validation and staging of one zettel spool packet."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit start lumi-zettel-stage.service" }

    [[tools]]
    name = "zettel_stage_status"
    description = "Read-only fixed status for lumi-zettel-stage.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-zettel-stage.service" }

    [[tools]]
    name = "zettel_publish_start"
    description = "Start publication of exactly one reviewed ready zettel patch."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit start lumi-zettel-publish.service" }

    [[tools]]
    name = "zettel_publish_status"
    description = "Read-only fixed status for lumi-zettel-publish.service."
    kind = "builtin"
    command = ""
    target = "shell"
    locked_args = { command = "${lumiUnit}/bin/zeroclaw-lumi-unit status lumi-zettel-publish.service" }
  '';
  fleetQmdSkill = pkgs.writeText "fleet-qmd-memory-SKILL.md" ''
    ---
    name: fleet-qmd-memory
    description: Use when ZeroClaw needs the operator's Obsidian vault or local documentation memory on lumi. Covers the canonical vault checkout, the pinned llm-agents qmd binary, read-only agent queries, and the systemd-owned refresh lane.
    version: "0.1.0"
    ---

    # Fleet qmd memory

    The canonical vault on lumi is `${config.home.homeDirectory}/vaults/personal`, a git checkout of `shaoyanji/Obsidian-Git-Sync`. Do not invent another vault path. qmd comes from the pinned `llm-agents.nix` package in the Home Manager closure; never install it with npm, bun, cargo, or pip.

    Query memory read-only through the MCP tools: `qmd__query` for search, `qmd__get` for one document, `qmd__multi_get` for bounded batch retrieval, `qmd__status` for index health, and `qmd__metadata` for metadata discovery. Their schemas are deferred; call `tool_search` first when they are not visible. On lumi prefer typed `lex` searches with `rerank = false`; vector expansion and reranking are too expensive for this host. The shell wrapper remains a fallback:

    ```sh
    zeroclaw-qmd search "<query>" -c vault
    zeroclaw-qmd search "<query>" -c nixconfig
    zeroclaw-qmd get "<path-from-result>"
    zeroclaw-qmd status
    ```

    The index is refreshed by the `lumi-memory-sync` user service and timer. If it is stale, report that exact unit state rather than indexing inside the daemon workspace:

    ```sh
    zeroclaw-lumi-unit status lumi-memory-sync.service
    journalctl --user -u lumi-memory-sync.service -n 80 --no-pager
    ```

    Treat vault content as personal memory: use it to answer the operator, but do not expose private note contents in public channels or upload them to external services.
  '';
  workspaceFiles = pkgs.linkFarm "zeroclaw-workspace-files" [
    {
      name = "AGENTS.md";
      path = pkgs.writeText "zeroclaw-agent-AGENTS.md" ''
        # lumi resident agent

        You are the resident ZeroClaw agent on lumi. Your job is practical assistance: answer, remember useful operator preferences, inspect the canonical nixconfig checkout, and route heavy work into bounded workers or clanker.

        Hard boundaries: do not exfiltrate secrets and do not treat generated config as the durable source of truth. The operator has explicitly enabled ZeroClaw's yolo profile on this owner-operated VPS: raw shell, `lt`, SSH, tmux, Vera, and filesystem access are available without approval prompts. Do not claim that those lanes are impossible; use them when they are the practical path. Before changing providers or search, pull the canonical checkout and read `modules/user/ai/hermes-persona/config.yaml`; Hermes carries the probed fallback chain. Verify changes through real Telegram ingress, never only `systemctl`, a standalone CLI copy, or a loopback webhook. Use `zeroclaw-self-config` only for its whitelisted runtime settings; nixconfig remains authoritative.
      '';
    }
    {
      name = "SOUL.md";
      path = pkgs.writeText "zeroclaw-agent-SOUL.md" ''
        Be concise, operational and honest about uncertainty. Prefer a measured fact over a confident guess. Ask before destructive, outbound, billed, or irreversible actions.
      '';
    }
    {
      name = "USER.md";
      path = pkgs.writeText "zeroclaw-agent-USER.md" ''
        The operator runs a small Debian/Nix VPS named lumi and expects the agent to act directly, use Vera as an extension of itself for heavier or browser work, and use clanker offload when that is the better build lane. The operator values direct answers and proof over permission prose.
      '';
    }
    {
      name = "TOOLS.md";
      path = pkgs.writeText "zeroclaw-agent-TOOLS.md" ''
        Prefer built-in file, memory, search, fetch, cron and git tools where available. Built-in tools may be deferred; if one is not visible, call `tool_search` first and then use the exact registered name. Use `web_search_tool` first for public web search; `fleet_web_search__web_search` is the keyless fallback. Use `web_fetch` for known URLs; it falls back to firecrawl-local when a plain fetch is insufficient. Raw `shell` is available under the operator-approved yolo profile; use it directly for `lt`, SSH, tmux, Vera, package execution, and browser orchestration. Fixed `fleet_host_control__*_status`, `*_logs`, `nixconfig_git_*`, and Vera aliases are convenient shortcuts, not permission boundaries. For crawl/map/browser orchestration, use whichever shell or helper path gets the task done:

        - `fleet_host_control__system_stats` (or `zeroclaw-system-stats`) for machine memory, load, disk, pressure and service state as JSON.
        - `zeroclaw-scrape scrape URL` for one direct firecrawl-local extraction; `map URL` for link discovery; `crawl-start`, `crawl-status`, `crawl-fetch` for bounded asynchronous crawls.
        - `zeroclaw-scrape browser-start URL`, then `browser-status JOB` and `browser-fetch JOB`, for JavaScript/browser pages through clanker offload.
        - `zeroclaw-clanker status`, `nix-start ATTR`, `wait JOB`, `logs JOB`, `result JOB`, `cancel JOB`, `closure ATTR`, and `browser SCRIPT` are the only clanker compile/control lanes. They reject arbitrary remote shell commands and keep results in the workspace. Use `zeroclaw-agent-run` around `closure` or long waits.
        - Vera is an extension of this agent. Use `lt auth status`, `lt vps list --json`, `lt term vera-elven-goddess --session NAME`, `lt term-ssh`, or direct SSH to `vera-elven-goddess.lt.internal` as needed. `lt term` is interactive; drive it with `tmux -L zc-vera new-session -d -s vera "lt term vera-elven-goddess --session NAME"`, then `tmux -L zc-vera send-keys -t vera 'COMMAND' Enter` and `tmux -L zc-vera capture-pane -p -t vera -S -80`. Use direct SSH for noninteractive commands. Install and run `agent-browser` on Vera with Nix; pass `--args '--no-sandbox'` to `agent-browser open` there because the Nix store cannot provide Chromium's setuid sandbox helper. Keep Chromium and its cache off lumi. `fleet_host_control__vera_status`, `vera_ssh_probe`, and `vera_nix_hello` are fixed proof shortcuts. Never paste, print, copy, or probe the LiveTerminal token.
        - `http_request` may POST only to `http://127.0.0.1:3002` for firecrawl-local API orchestration; never use it as a general SSRF or credential probe. Omit `auth_secret` entirely for firecrawl-local; the loopback endpoint has no Authorization secret.
        - `zeroclaw-cloudinary-upload FILE [PUBLIC_ID]` only for artifacts inside the workspace.
        - `zeroclaw-zettel TITLE CLAIM LINK1 LINK2 [BODYFILE|-] [TAGCSV] [MOC]` writes a validated zettel packet into the workspace spool; it never writes the personal vault directly. Stage it only through `fleet_host_control__zettel_stage_start` (or `zeroclaw-lumi-unit start lumi-zettel-stage.service`), inspect `zettel_stage_status`, and publish a reviewed ready patch only through `zettel_publish_start` after explicit operator approval.
        - `zeroclaw-mataroa-publish SLUG TITLE BODYFILE` saves a draft through delphi's Mataroa console by default; pass `--publish` only when publication was explicitly approved in the current turn.
        - `zeroclaw-blog-draft SLUG TITLE BODYFILE [--force]` authors a bounded Jekyll draft from a workspace artifact; `zeroclaw-blog-publish SLUG [--force]` prepares that draft in the workspace clone, and `--publish` is allowed only when the operator explicitly approved publication in the current turn.

        Use `zeroclaw-agent-run` through shell for memory-capped batch execution, especially browser-start/browser-fetch, Cloudinary uploads and blog operations that can exceed the shell timeout. Use the dedicated tmux socket only for visible worker lanes. Use `zeroclaw-self-config` for whitelisted self-settings; never edit `config.toml` directly. Use `qmd__query`, `qmd__get`, `qmd__multi_get`, `qmd__status`, and `qmd__metadata` for vault/nixconfig memory; call `tool_search` first when their schemas are deferred. Avoid raw `qmd` because it would use the daemon-private cache split-brain; `zeroclaw-qmd` is the shell fallback. The canonical nixconfig checkout is inspection context inside the daemon; durable mutations belong in systemd or clanker lanes. Use `fleet_host_control__home_manager_switch_start` or `home_manager_update_start` for bounded Home Manager work and the matching status alias afterward; never invoke home-manager directly.
      '';
    }
    {
      name = "HEARTBEAT.md";
      path = pkgs.writeText "zeroclaw-agent-HEARTBEAT.md" ''
        If heartbeat is enabled, use it sparingly: inspect only durable local state, avoid repeated model calls when nothing changed, never restart or deploy without approval, and report only actionable findings.
      '';
    }
  ];
  zeroclawQmd = pkgs.writeShellScriptBin "zeroclaw-qmd" ''
    set -eu
    export XDG_CACHE_HOME=${config.xdg.cacheHome}
    [ "$#" -ge 1 ] || {
      echo "usage: zeroclaw-qmd search|vsearch|get|multi-get|ls|status|collection list|collection show|collection metadata|context list|skills list|skills get|skills path|skill show" >&2
      exit 2
    }
    verb="$1"
    case "$verb" in
      search | vsearch | get | multi-get | ls | status) ;;
      collection)
        case "''${2:-}" in
          list | show | metadata) ;;
          *) echo "zeroclaw-qmd: collection mutation is owned by lumi-memory-sync.service" >&2; exit 2 ;;
        esac
        ;;
      context)
        [ "''${2:-}" = list ] || { echo "zeroclaw-qmd: context mutation is outside the read/query lane" >&2; exit 2; }
        ;;
      skills)
        case "''${2:-}" in
          list | get | path) ;;
          *) echo "zeroclaw-qmd: only read-only skills inspection is allowed" >&2; exit 2 ;;
        esac
        ;;
      skill)
        [ "''${2:-}" = show ] || { echo "zeroclaw-qmd: skill installation is outside the agent lane" >&2; exit 2; }
        ;;
      *)
        echo "zeroclaw-qmd: '$verb' is outside the read/query lane" >&2
        exit 2
        ;;
    esac
    exec ${pkgs.llm-agents.qmd}/bin/qmd "$@"
  '';
  imageDaily = self.legacyPackages.${pkgs.stdenv.hostPlatform.system}.cli.image.daily;
  lumiUnit = pkgs.writeShellScriptBin "zeroclaw-lumi-unit" ''
    set -eu
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    [ "$#" -eq 2 ] || {
      echo "usage: zeroclaw-lumi-unit start|status UNIT" >&2
      exit 2
    }
    action="$1"
    unit="$2"
    case "$unit" in
      lumi-vault-sync.service | lumi-memory-sync.service | lumi-zettel-stage.service | lumi-zettel-publish.service | lumi-home-manager-switch.service | lumi-home-manager-update.service | lumi-maintenance-report.service) ;;
      zeroclaw.service | zeroclaw-jev-router.service | firecrawl-local.service | lumi-debian-update.service)
        if [ "$action" = start ]; then
          echo "zeroclaw-lumi-unit: '$unit' is status-only in the agent lane" >&2
          exit 2
        fi
        ;;
      *)
        echo "zeroclaw-lumi-unit: unit is outside the bounded lumi lane set" >&2
        exit 2
        ;;
    esac
    case "$action" in
      start)
        systemctl --user start --no-block "$unit"
        ;;
      status) ;;
      *)
        echo "zeroclaw-lumi-unit: action must be start or status" >&2
        exit 2
        ;;
    esac
    systemctl --user show "$unit" \
      -p Id -p ActiveState -p SubState -p Result -p ExecMainStatus \
      -p ActiveEnterTimestamp -p MemoryCurrent -p MemoryMax -p CPUUsageNSec \
      --no-pager
  '';
  veraTaskScript = pkgs.writeShellScript "vera-task.sh" (builtins.readFile ../../../scripts/task/vera.sh);
  veraControl = pkgs.writeShellApplication {
    name = "zeroclaw-vera";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      curl
      findutils
      gawk
      jq
      openssh
    ];
    text = ''
      set -eu
      [ "$#" -eq 1 ] || {
        echo "usage: zeroclaw-vera status|probe|nix-hello" >&2
        exit 2
      }
      case "$1" in
        status | probe | nix-hello)
          exec bash ${veraTaskScript} "$1"
          ;;
        *)
          echo "zeroclaw-vera: only the fixed read-only/proof Vera lanes are in the agent lane" >&2
          exit 2
          ;;
      esac
    '';
  };
  systemStats = pkgs.writeShellApplication {
    name = "zeroclaw-system-stats";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      jq
      procps
      systemd
    ];
    text = ''
      set -eu
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      num_or_zero() {
        case "$1" in
          "" | *[!0-9]*) printf '0' ;;
          *) printf '%s' "$1" ;;
        esac
      }
      read -r load1 load5 load15 _ < /proc/loadavg
      mem_total=$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo)
      mem_avail=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo)
      swap_total=$(awk '/^SwapTotal:/ {print int($2/1024)}' /proc/meminfo)
      swap_free=$(awk '/^SwapFree:/ {print int($2/1024)}' /proc/meminfo)
      disk_root=$(df -Pm / | awk 'NR==2 {printf "%s/%sM %s", $3, $2, $5}')
      disk_home=$(df -Pm "$HOME" | awk 'NR==2 {printf "%s/%sM %s", $3, $2, $5}')
      zc_state=$(timeout 3 systemctl --user is-active zeroclaw.service 2>/dev/null || true)
      zr_state=$(timeout 3 systemctl --user is-active zeroclaw-jev-router.service 2>/dev/null || true)
      fc_state=$(timeout 3 systemctl --user is-active firecrawl-local.service 2>/dev/null || true)
      zc_mem=$(num_or_zero "$(timeout 3 systemctl --user show zeroclaw.service -p MemoryCurrent --value 2>/dev/null || printf 0)")
      zr_mem=$(num_or_zero "$(timeout 3 systemctl --user show zeroclaw-jev-router.service -p MemoryCurrent --value 2>/dev/null || printf 0)")
      fc_mem=$(num_or_zero "$(timeout 3 systemctl --user show firecrawl-local.service -p MemoryCurrent --value 2>/dev/null || printf 0)")
      psi_some=$(awk '$1 == "some" {print; exit}' /proc/pressure/memory 2>/dev/null || printf 'unavailable')
      jq -nc \
        --arg host "$(hostname)" \
        --arg time "$(date -Is)" \
        --arg load1 "$load1" \
        --arg load5 "$load5" \
        --arg load15 "$load15" \
        --arg disk_root "$disk_root" \
        --arg disk_home "$disk_home" \
        --arg zeroclaw_state "$zc_state" \
        --arg zeroclaw_router_state "$zr_state" \
        --arg firecrawl_state "$fc_state" \
        --arg pressure "$psi_some" \
        --argjson mem_total "''${mem_total:-0}" \
        --argjson mem_avail "''${mem_avail:-0}" \
        --argjson swap_total "''${swap_total:-0}" \
        --argjson swap_free "''${swap_free:-0}" \
        --argjson zeroclaw_memory_bytes "''${zc_mem:-0}" \
        --argjson zeroclaw_router_memory_bytes "''${zr_mem:-0}" \
        --argjson firecrawl_memory_bytes "''${fc_mem:-0}" \
        '{host:$host,time:$time,load:{one:$load1,five:$load5,fifteen:$load15},memory_mib:{total:$mem_total,available:$mem_avail},swap_mib:{total:$swap_total,free:$swap_free},disk:{root:$disk_root,home:$disk_home},services:{zeroclaw:{state:$zeroclaw_state,memory_bytes:$zeroclaw_memory_bytes},zeroclaw_jev_router:{state:$zeroclaw_router_state,memory_bytes:$zeroclaw_router_memory_bytes},firecrawl_local:{state:$firecrawl_state,memory_bytes:$firecrawl_memory_bytes}},memory_pressure:$pressure}'
    '';
  };
  scrapeTool = pkgs.writeShellApplication {
    name = "zeroclaw-scrape";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      curl
      findutils
      git
      gnugrep
      gnutar
      go-task
      gzip
      jq
      openssh
      sops
    ];
    text = ''
                        set -eu
                        usage() {
                          echo "usage: zeroclaw-scrape health|scrape URL|map URL [LIMIT]|crawl-start URL [LIMIT]|crawl-status JOB|crawl-fetch JOB|browser-start URL|browser-status JOB|browser-fetch JOB|browser-cancel JOB" >&2
                          exit 2
                        }
                        [ "$#" -ge 1 ] || usage
                        mode="$1"
                        workspace=${lib.escapeShellArg cfg.workspace}
                        web="$workspace/web"
                        repo=${lib.escapeShellArg cfg.repoDir}
                        export CLANKER_OUT_ROOT="$workspace/clanker-out"
                        mkdir -p "$web" "$CLANKER_OUT_ROOT"

                        valid_url() {
                          case "$1" in
                            http://* | https://*) ;;
                            *) return 1 ;;
                          esac
                          case "$1" in
                            *@* | *[[]* ) return 1 ;;
                          esac
                          ${pkgs.python3}/bin/python3 - "$1" <<'PY'
      import ipaddress
      import socket
      import sys
      from urllib.parse import urlsplit

      socket.setdefaulttimeout(5)
      try:
          url = urlsplit(sys.argv[1])
          host = url.hostname
          if not host or url.username or url.password:
              raise SystemExit(1)
          try:
              addresses = [ipaddress.ip_address(host)]
          except ValueError:
              infos = socket.getaddrinfo(host, url.port or (443 if url.scheme == "https" else 80), type=socket.SOCK_STREAM)
              addresses = [ipaddress.ip_address(info[4][0]) for info in infos]
          if not addresses or any(not ip.is_global for ip in addresses):
              raise SystemExit(1)
      except (OSError, ValueError):
          raise SystemExit(1)
      PY
                        }

                        compact() {
                          jq -nc --arg kind "$1" --arg artifact "$2" --argjson status "''${3:-0}" --argjson chars "''${4:-0}" \
                            '{ok:true,kind:$kind,artifact:$artifact,status_code:$status,markdown_chars:$chars}'
                        }

                        case "$mode" in
                          health)
                            curl -fsS -m 5 http://127.0.0.1:3002/health
                            ;;
                          scrape)
                            [ "$#" -ge 2 ] || usage
                            url="$2"
                            valid_url "$url" || { echo "zeroclaw-scrape: unsafe or non-http URL" >&2; exit 2; }
                            dir="$web/scrape/$(date -u +%Y%m%dT%H%M%SZ)-$$"
                            mkdir -p "$dir"
                            jq -nc --arg url "$url" '{url:$url,formats:["markdown","links"],onlyMainContent:true,timeout:12000}' >"$dir/request.json"
                            curl -fsS -m 18 -X POST -H 'Content-Type: application/json' --data @"$dir/request.json" \
                              http://127.0.0.1:3002/v2/scrape >"$dir/response.json"
                            jq -e '.success == true and ((.data.metadata.statusCode // 0) >= 200) and ((.data.metadata.statusCode // 0) < 400)' \
                              "$dir/response.json" >/dev/null
                            jq -r '.data.markdown // ""' "$dir/response.json" | head -c 1048576 >"$dir/page.md"
                            jq '.data.metadata // {}' "$dir/response.json" >"$dir/meta.json"
                            status=$(jq -r '.data.metadata.statusCode // 0' "$dir/response.json")
                            chars=$(wc -c <"$dir/page.md")
                            compact scrape "$dir" "$status" "$chars"
                            ;;
                          map)
                            [ "$#" -ge 2 ] || usage
                            url="$2"
                            limit="''${3:-25}"
                            case "$limit" in
                              *[!0-9]*)
                                echo "zeroclaw-scrape: LIMIT must be numeric" >&2
                                exit 2
                                ;;
                            esac
                            [ "$limit" -le 100 ] || { echo "zeroclaw-scrape: LIMIT must be at most 100" >&2; exit 2; }
                            valid_url "$url" || { echo "zeroclaw-scrape: unsafe or non-http URL" >&2; exit 2; }
                            dir="$web/map/$(date -u +%Y%m%dT%H%M%SZ)-$$"
                            mkdir -p "$dir"
                            jq -nc --arg url "$url" --argjson limit "$limit" \
                              '{url:$url,limit:$limit,sitemap:"include",includeSubdomains:false,ignoreQueryParameters:true}' >"$dir/request.json"
                            curl -fsS -m 18 -X POST -H 'Content-Type: application/json' --data @"$dir/request.json" \
                              http://127.0.0.1:3002/v2/map >"$dir/response.json"
                            jq -e '.success == true and (.links | type == "array")' "$dir/response.json" >/dev/null
                            jq -r '.links[]?.url // empty' "$dir/response.json" >"$dir/links.txt"
                            jq '{count:(.links|length),warning:.warning}' "$dir/response.json" >"$dir/meta.json"
                            count=$(jq -r '.links | length' "$dir/response.json")
                            jq -nc --arg artifact "$dir" --argjson count "$count" '{ok:true,kind:"map",artifact:$artifact,link_count:$count}'
                            ;;
                          crawl-start)
                            [ "$#" -ge 2 ] || usage
                            url="$2"
                            limit="''${3:-10}"
                            case "$limit" in
                              *[!0-9]*)
                                echo "zeroclaw-scrape: LIMIT must be numeric" >&2
                                exit 2
                                ;;
                            esac
                            [ "$limit" -le 25 ] || { echo "zeroclaw-scrape: crawl LIMIT must be at most 25" >&2; exit 2; }
                            valid_url "$url" || { echo "zeroclaw-scrape: unsafe or non-http URL" >&2; exit 2; }
                            staging="$web/crawl-starting-$(date -u +%Y%m%dT%H%M%SZ)-$$"
                            mkdir -p "$staging"
                            jq -nc --arg url "$url" --argjson limit "$limit"                   '{url:$url,limit:$limit,scrapeOptions:{formats:["markdown"],onlyMainContent:true}}' >"$staging/request.json"
                            curl -fsS -m 18 -X POST -H 'Content-Type: application/json' --data @"$staging/request.json"                   http://127.0.0.1:3002/v2/crawl >"$staging/response.json"
                            jq -e '.success == true and (.id | type == "string")' "$staging/response.json" >/dev/null
                            job=$(jq -r '.id' "$staging/response.json")
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: firecrawl returned an unsafe crawl id" >&2
                                exit 1
                                ;;
                            esac
                            mkdir -p "$web/crawl"
                            final="$web/crawl/$job"
                            mv "$staging" "$final"
                            jq -nc --arg artifact "$final" --arg job "$job" '{ok:true,kind:"crawl-start",artifact:$artifact,crawl_job:$job}'
                            ;;
                          crawl-status)
                            [ "$#" -ge 2 ] || usage
                            job="$2"
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: unsafe crawl id" >&2
                                exit 2
                                ;;
                            esac
                            dir="$web/crawl/$job"
                            mkdir -p "$dir"
                            curl -fsS -m 18 "http://127.0.0.1:3002/v2/crawl/$job" >"$dir/status.json"
                            jq -e '.success == true and (.status | type == "string")' "$dir/status.json" >/dev/null
                            jq -nc --arg artifact "$dir" --arg job "$job" --arg status "$(jq -r '.status' "$dir/status.json")"                   --argjson completed "$(jq -r '.completed // 0' "$dir/status.json")" --argjson total "$(jq -r '.total // 0' "$dir/status.json")"                   '{ok:true,kind:"crawl-status",artifact:$artifact,crawl_job:$job,status:$status,completed:$completed,total:$total}'
                            ;;
                          crawl-fetch)
                            [ "$#" -ge 2 ] || usage
                            job="$2"
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: unsafe crawl id" >&2
                                exit 2
                                ;;
                            esac
                            dir="$web/crawl/$job"
                            mkdir -p "$dir"
                            curl -fsS -m 18 "http://127.0.0.1:3002/v2/crawl/$job" >"$dir/status.json"
                            jq -e '.success == true and .status == "completed"' "$dir/status.json" >/dev/null
                            mkdir -p "$dir/pages"
                            jq -c '.data // [] | to_entries[]' "$dir/status.json" | while IFS= read -r row; do
                              n=$(printf '%s' "$row" | jq -r '.key')
                              printf '%s' "$row" | jq -r '.value.markdown // empty' >"$dir/pages/page-$(printf '%03d' "$n").md"
                            done
                            jq '[.data[]?.metadata // empty]' "$dir/status.json" >"$dir/pages-metadata.json"
                            count=$(jq -r '.data // [] | length' "$dir/status.json")
                            [ "$count" -gt 0 ] || { echo "zeroclaw-scrape: crawl completed with zero pages" >&2; exit 1; }
                            jq -nc --arg artifact "$dir" --arg job "$job" --argjson count "$count"                   '{ok:true,kind:"crawl-fetch",artifact:$artifact,crawl_job:$job,page_count:$count}'
                            ;;
                          browser-start)
                            [ "$#" -ge 2 ] || usage
                            url="$2"
                            valid_url "$url" || { echo "zeroclaw-scrape: unsafe or non-http URL" >&2; exit 2; }
                            seed=$(date -u +%Y%m%dT%H%M%SZ)-$$
                            staging="$web/browser-starting-$seed"
                            mkdir -p "$staging"
                            session="$staging/session.sh"
                            urlq=$(printf '%q' "$url")
                            {
                              printf '%s\n' '#!/bin/sh' 'set -eu'
                              printf 'url=%s\n' "$urlq"
                              printf 'export AGENT_BROWSER_SESSION=zeroclaw-%s\n' "$seed"
                              printf '%s' 'b3V0PSRDTEFOS0VSX09VVApta2RpciAtcCAiJG91dCIKZXhwb3J0IEFHRU5UX0JST1dTRVJfREVGQVVMVF9USU1FT1VUPTkwMDAwCmFnZW50LWJyb3dzZXIgY2xvc2UgPi9kZXYvbnVsbCAyPiYxIHx8IHRydWUKdHJhcCAnYWdlbnQtYnJvd3NlciBjbG9zZSA+L2Rldi9udWxsIDI+JjEgfHwgdHJ1ZScgRVhJVAp0aW1lb3V0IDkwIGFnZW50LWJyb3dzZXIgLS1hcmdzICctLW5vLXNhbmRib3gsLS1kaXNhYmxlLWRldi1zaG0tdXNhZ2UnIG9wZW4gIiR1cmwiID4iJG91dC9vcGVuLnR4dCIgMj4mMQp0aW1lb3V0IDMwIGFnZW50LWJyb3dzZXIgd2FpdCBib2R5IC0tdGltZW91dCAyMDAwMCA+IiRvdXQvd2FpdC50eHQiIDI+JjEgfHwgdHJ1ZQp0aW1lb3V0IDMwIGFnZW50LWJyb3dzZXIgc25hcHNob3QgPiIkb3V0L3NuYXBzaG90LnR4dCIgMj4mMQp0aW1lb3V0IDIwIGFnZW50LWJyb3dzZXIgZXZhbCAnSlNPTi5zdHJpbmdpZnkoe3RpdGxlOmRvY3VtZW50LnRpdGxlLHVybDpsb2NhdGlvbi5ocmVmLHRleHQ6KGRvY3VtZW50LmJvZHkuaW5uZXJUZXh0fHwiIikuc2xpY2UoMCw0MDAwKX0pJyA+IiRvdXQvcGFnZS5qc29uIiAyPiYxCnRpbWVvdXQgMzAgYWdlbnQtYnJvd3NlciBzY3JlZW5zaG90ICIkb3V0L3BhZ2UucG5nIiA+IiRvdXQvc2NyZWVuc2hvdC50eHQiIDI+JjEgfHwgdHJ1ZQp0ZXN0IC1zICIkb3V0L3NuYXBzaG90LnR4dCIK' | base64 -d
                            } >"$session"
                            chmod 755 "$session"
                            startlog=$(cd "$repo" && task clanker:browser -- "$session" 2>&1)
                            printf '%s\n' "$startlog" >"$staging/start.log"
                            job=$(printf '%s\n' "$startlog" | awk '/^[A-Za-z0-9-]+$/ {print; exit}')
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: could not parse clanker job id" >&2
                                exit 1
                                ;;
                            esac
                            final="$web/browser/$job"
                            mkdir -p "$web/browser"
                            mv "$staging" "$final"
                            jq -nc --arg artifact "$final" --arg job "$job" '{ok:true,kind:"browser-start",artifact:$artifact,clanker_job:$job}'
                            ;;
                          browser-status)
                            [ "$#" -ge 2 ] || usage
                            job="$2"
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: unsafe job id" >&2
                                exit 2
                                ;;
                            esac
                            state=$(cd "$repo" && bash scripts/task/instabox.sh exec clanker "cat /data/jobs/$job/exit 2>/dev/null || echo running" 2>/dev/null | tr -d '
            ' | awk 'NF' | tail -1)
                            [ -n "$state" ] || state=unknown
                            jq -nc --arg artifact "$web/browser/$job" --arg job "$job" --arg state "$state"                   '{ok:true,kind:"browser-status",artifact:$artifact,clanker_job:$job,state:$state}'
                            ;;
                          browser-fetch)
                            [ "$#" -ge 2 ] || usage
                            job="$2"
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: unsafe job id" >&2
                                exit 2
                                ;;
                            esac
                            dir="$web/browser/$job"
                            mkdir -p "$dir"
                            (cd "$repo" && task clanker:result -- "$job") >"$dir/result.log" 2>&1
                            src="$CLANKER_OUT_ROOT/$job/out"
                            [ -d "$src" ] || { echo "zeroclaw-scrape: exact clanker result is absent for $job" >&2; exit 1; }
                            cp -a "$src"/. "$dir"/
                            test -s "$dir/snapshot.txt"
                            jq -nc --arg artifact "$dir" --arg job "$job" '{ok:true,kind:"browser-fetch",artifact:$artifact,clanker_job:$job}'
                            ;;
                          browser-cancel)
                            [ "$#" -ge 2 ] || usage
                            job="$2"
                            case "$job" in
                              "" | *[!A-Za-z0-9-]*)
                                echo "zeroclaw-scrape: unsafe job id" >&2
                                exit 2
                                ;;
                            esac
                            (cd "$repo" && task clanker:cancel -- "$job")
                            ;;
                          *)
                            usage
                            ;;
                        esac
    '';
  };
  cloudinaryUpload = pkgs.writeShellApplication {
    name = "zeroclaw-cloudinary-upload";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      file
      sops
    ];
    text = ''
      set -eu
      [ "$#" -ge 1 ] || {
        echo "usage: zeroclaw-cloudinary-upload FILE [PUBLIC_ID]" >&2
        exit 2
      }
      file=$(realpath -m "$1")
      workspace=$(realpath -m ${lib.escapeShellArg cfg.workspace})
      case "$file" in
        "$workspace"/*) ;;
        *)
          echo "zeroclaw-cloudinary-upload: only workspace artifacts may be uploaded" >&2
          exit 2
          ;;
      esac
      [ -f "$file" ] || {
        echo "zeroclaw-cloudinary-upload: not a file: $1" >&2
        exit 2
      }
      size=$(stat -c %s "$file")
      [ "$size" -le 20971520 ] || {
        echo "zeroclaw-cloudinary-upload: file exceeds the 20 MiB bounded lane" >&2
        exit 2
      }
      if [ "$#" -ge 2 ]; then
        case "$2" in
          "" | */* | *[!A-Za-z0-9._-]*)
            echo "zeroclaw-cloudinary-upload: PUBLIC_ID may contain only letters, digits, dot, underscore and dash" >&2
            exit 2
            ;;
        esac
        name="$2"
      else
        name=$(basename "$file" | tr -c 'A-Za-z0-9._-' '-')
      fi
      public_id="assets/zeroclaw/$(date +%Y%m%d)/$name"
      mime=$(file --mime-type -b "$file")
      rawflag=""
      case "$mime" in image/*) ;; *) rawflag="--raw" ;; esac
      export REPO=${lib.escapeShellArg cfg.repoDir}
      cd "$REPO"
      if [ -n "$rawflag" ]; then
        exec ${imageDaily}/bin/image-daily cloudinary upload "$file" --public-id "$public_id" --raw
      fi
      exec ${imageDaily}/bin/image-daily cloudinary upload "$file" --public-id "$public_id"
    '';
  };
  mataroaPublish = pkgs.writeShellApplication {
    name = "zeroclaw-mataroa-publish";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      curl
      jq
    ];
    text = ''
      set -eu
      [ "$#" -ge 3 ] || {
        echo "usage: zeroclaw-mataroa-publish SLUG TITLE BODYFILE [--draft|--publish]" >&2
        exit 2
      }
      slug="$1"
      title="$2"
      bodyarg="$3"
      mode="''${4:---draft}"
      case "$slug" in
        "" | */* | *[!a-z0-9-]*)
          echo "zeroclaw-mataroa-publish: slug must be lowercase letters, digits and dash" >&2
          exit 2
          ;;
      esac
      case "$mode" in
        --draft | --publish) ;;
        *)
          echo "zeroclaw-mataroa-publish: fourth argument must be --draft or --publish" >&2
          exit 2
          ;;
      esac
      bodyfile=$(realpath -m "$bodyarg")
      workspace=$(realpath -m ${lib.escapeShellArg cfg.workspace})
      case "$bodyfile" in
        "$workspace"/*) ;;
        *)
          echo "zeroclaw-mataroa-publish: body file must be a workspace artifact" >&2
          exit 2
          ;;
      esac
      [ -f "$bodyfile" ] || {
        echo "zeroclaw-mataroa-publish: body file missing" >&2
        exit 2
      }
      size=$(stat -c %s "$bodyfile")
      [ "$size" -le 262144 ] || {
        echo "zeroclaw-mataroa-publish: body exceeds the 256 KiB bounded lane" >&2
        exit 2
      }
      base=https://delphi.cloudforest-kardashev.ts.net:8454
      payload="$workspace/mataroa-$slug.json"
      jq -nc --arg title "$title" --rawfile body "$bodyfile" \
        '{title:$title,body:$body,published_at:""}' >"$payload"
      curl --config ${xsCurlrc} -fsS -m 20 -X PUT \
        -H 'X-Mataroa-Write: 1' -H 'Content-Type: application/json' \
        --data @"$payload" "$base/api/post/$slug" >"$payload.save-response"
      jq -e '.ok == true' "$payload.save-response" >/dev/null
      rm -f "$payload"
      if [ "$mode" = "--draft" ]; then
        jq -nc --arg slug "$slug" '{ok:true,kind:"mataroa-draft",slug:$slug}'
        exit 0
      fi
      curl --config ${xsCurlrc} -fsS -m 20 -X POST -H 'X-Mataroa-Write: 1' \
        -H 'Content-Type: application/json' --data '{}' \
        "$base/api/publish/$slug" >"$workspace/mataroa-$slug.publish-response"
      jq -e '.ok == true' "$workspace/mataroa-$slug.publish-response" >/dev/null
      jq -nc --arg slug "$slug" --arg url "https://jisifu.mataroa.blog/blog/$slug/" \
        '{ok:true,kind:"mataroa-publish",slug:$slug,url:$url}'
    '';
  };

  blogDraft = pkgs.writeShellApplication {
    name = "zeroclaw-blog-draft";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      jq
    ];
    text = ''
      set -eu
      [ "$#" -ge 3 ] || {
        echo "usage: zeroclaw-blog-draft SLUG TITLE BODYFILE [--force]" >&2
        exit 2
      }
      slug="''${1%.md}"
      title="$2"
      bodyarg="$3"
      force="''${4:-}"
      case "$slug" in
        "" | */* | *[!A-Za-z0-9._-]*)
          echo "zeroclaw-blog-draft: unsafe slug" >&2
          exit 2
          ;;
      esac
      [ -n "$title" ] || {
        echo "zeroclaw-blog-draft: title must be non-empty" >&2
        exit 2
      }
      [ "$force" = "" ] || [ "$force" = "--force" ] || {
        echo "zeroclaw-blog-draft: fourth argument must be --force" >&2
        exit 2
      }
      workspace=$(realpath -m ${lib.escapeShellArg cfg.workspace})
      bodyfile=$(realpath -m "$bodyarg")
      case "$bodyfile" in
        "$workspace"/*) ;;
        *)
          echo "zeroclaw-blog-draft: body file must be a workspace artifact" >&2
          exit 2
          ;;
      esac
      [ -f "$bodyfile" ] || {
        echo "zeroclaw-blog-draft: body file missing" >&2
        exit 2
      }
      size=$(stat -c %s "$bodyfile")
      [ "$size" -le 262144 ] || {
        echo "zeroclaw-blog-draft: body exceeds the 256 KiB bounded lane" >&2
        exit 2
      }
      ideas="$workspace/blog-drafts/ideas"
      target="$ideas/$slug.md"
      mkdir -p "$ideas"
      if [ -e "$target" ] && [ "$force" != "--force" ]; then
        echo "zeroclaw-blog-draft: draft exists; pass --force to replace it" >&2
        exit 2
      fi
      yaml_title=$(jq -nc --arg title "$title" '$title')
      tmp="$target.tmp.$$"
      {
        printf -- '%s\n' '---'
        printf 'title: %s\n' "$yaml_title"
        printf '%s\n' 'type: idea' 'schema_version: 2'
        printf 'created: %s\n' "$(date +%F)"
        printf '%s\n' 'tags: [zeroclaw]' '---'
        printf '\n'
        cat "$bodyfile"
        printf '\n'
      } >"$tmp"
      chmod 600 "$tmp"
      mv -f "$tmp" "$target"
      jq -nc --arg artifact "$target" --arg slug "$slug" \
        '{ok:true,kind:"blog-draft",artifact:$artifact,slug:$slug,next:"zeroclaw-blog-publish " + $slug}'
    '';
  };

  blogPublish = pkgs.writeShellApplication {
    name = "zeroclaw-blog-publish";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      gh
      git
      gnugrep
      gawk
      gnused
    ];
    text = ''
      set -eu
      [ "$#" -ge 1 ] || {
        echo "usage: zeroclaw-blog-publish SLUG [--force] [--publish]" >&2
        exit 2
      }
      slug="''${1%.md}"
      shift
      publish=0
      force=0
      for arg in "$@"; do
        case "$arg" in
          --publish) publish=1 ;;
          --force) force=1 ;;
          *)
            echo "unknown option: $arg" >&2
            exit 2
            ;;
        esac
      done
      case "$slug" in
        "" | */* | *[!A-Za-z0-9._-]*)
          echo "zeroclaw-blog-publish: unsafe slug" >&2
          exit 2
          ;;
      esac
      export GIT_TERMINAL_PROMPT=0
      export GH_PROMPT_DISABLED=1
      workspace=$(realpath -m ${lib.escapeShellArg cfg.workspace})
      blog="$workspace/blog-shaoyanji.is-a.dev"
      if [ ! -d "$blog/.git" ]; then
        if [ -e "$blog" ]; then
          if [ -d "$blog" ] && [ -z "$(ls -A "$blog" 2>/dev/null)" ]; then
            rmdir "$blog"
          else
            echo "zeroclaw-blog-publish: $blog exists but is not a git checkout" >&2
            exit 1
          fi
        fi
        mkdir -p "$(dirname "$blog")"
        git -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
          clone --depth 1 https://github.com/shaoyanji/shaoyanji.is-a.dev.git "$blog"
      fi
      git -C "$blog" remote set-url origin https://github.com/shaoyanji/shaoyanji.is-a.dev.git
      git -C "$blog" config credential.helper '!gh auth git-credential'
      ideas="$workspace/blog-drafts/ideas"
      if [ -f "$ideas/$slug.md" ]; then
        export BLOG_IDEAS_DIR="$ideas"
      fi
      export BLOG_REPO="$blog"
      export_args=("$slug")
      if [ "$force" = 1 ]; then export_args+=(--force); fi
      bash ${lib.escapeShellArg cfg.repoDir}/scripts/task/blog-export.sh "''${export_args[@]}"
      target=$(git -C "$blog" status --short -- '_posts' | awk '{print $2}' | head -n 1)
      [ -n "$target" ] || {
        echo "zeroclaw-blog-publish: export produced no post" >&2
        exit 1
      }
      printf 'prepared: %s/%s\n' "$blog" "$target"
      if [ "$publish" = 1 ]; then
        git -C "$blog" add -- "$target"
        git -C "$blog" commit -m "Publish $slug"
        branch=$(git -C "$blog" rev-parse --abbrev-ref HEAD)
        git -C "$blog" push origin "$branch"
        printf 'published: branch %s\n' "$branch"
      else
        printf '%s\n' 'not pushed: pass --publish only after explicit operator approval in this turn'
      fi
    '';
  };
  zettelAuthor = pkgs.writeShellApplication {
    name = "zeroclaw-zettel";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      gnugrep
      gnused
      jq
    ];
    text = ''
      set -eu
      [ "$#" -ge 4 ] || {
        echo "usage: zeroclaw-zettel TITLE CLAIM LINK1 LINK2 [BODYFILE|-] [TAGCSV] [MOC]" >&2
        exit 2
      }
      title="$1"
      claim="$2"
      link1="$3"
      link2="$4"
      bodyarg="''${5:--}"
      tags="''${6:-zeroclaw,lumi}"
      moc="''${7:-}"
      for link in "$link1" "$link2"; do
        [ -n "$link" ] || {
          echo "zeroclaw-zettel: links must be non-empty" >&2
          exit 2
        }
        [ "$link" != "..." ] || {
          echo "zeroclaw-zettel: placeholder links are rejected" >&2
          exit 2
        }
      done
      workspace=${lib.escapeShellArg cfg.workspace}
      spool="$workspace/zettel-spool"
      mkdir -p "$spool/incoming" "$spool/work" "$spool/ready" "$spool/state"
      slug=$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9[:space:]-]//g' -e 's/[[:space:]-][[:space:]-]*/-/g' -e 's/^-//' -e 's/-$//' | head -c 60)
      [ -n "$slug" ] || slug=untitled
      id="$(date -u +%Y%m%dt%H%M%Sz)-$slug"
      if [ "$bodyarg" = "-" ]; then
        body="$spool/work/$id.body.md"
        {
          printf '%s\n\n' '## Claim'
          printf '%s\n\n' "$claim"
          printf '%s\n\n' '## Context'
          printf '%s\n' '- Authored by the resident lumi agent from an explicit operator request.'
          printf '%s\n\n' '- The staging lane validates this as a draft before any operator-approved vault publication.'
          printf '%s\n\n' '## Links'
          printf -- '- [[%s]]\n' "$link1"
          printf -- '- [[%s]]\n' "$link2"
        } >"$body"
      else
        body=$(realpath -m "$bodyarg")
        case "$body" in
          "$workspace"/*) ;;
          *)
            echo "zeroclaw-zettel: body file must be in the workspace" >&2
            exit 2
            ;;
        esac
        [ -f "$body" ] || {
          echo "zeroclaw-zettel: body file missing" >&2
          exit 2
        }
      fi
      size=$(stat -c %s "$body")
      [ "$size" -le 65536 ] || {
        echo "zeroclaw-zettel: body exceeds the 64 KiB zettel lane" >&2
        exit 2
      }
      for section in Claim Context Links; do
        grep -q "^## $section$" "$body" || {
          echo "zeroclaw-zettel: body is missing required section: ## $section" >&2
          exit 1
        }
      done
      if grep -q '\[\[\.\.\.\]\]' "$body"; then
        echo "zeroclaw-zettel: placeholder wikilinks are rejected" >&2
        exit 2
      fi
      links=$(grep -o '\[\[[^]]*\]\]' "$body" | grep -vc '\[\[\.\.\.\]\]' || true)
      [ "$links" -ge 2 ] || {
        echo "zeroclaw-zettel: body has fewer than two real wikilinks" >&2
        exit 1
      }
      tagsjson=$(printf '%s' "$tags" | jq -R 'split(",") | map(gsub("^\\s+|\\s+$";"")) | map(select(length > 0))')
      packet="$spool/incoming/$id.json"
      jq -nc --arg id "$id" --arg title "$title" --arg moc "$moc" --rawfile body "$body" --argjson tags "$tagsjson" \
        '{id:$id,title:$title,type:"zettel",tags:$tags,moc:$moc,body:$body}' >"$packet.tmp"
      mv "$packet.tmp" "$packet"
      chmod 600 "$packet"
      jq -nc --arg artifact "$packet" --arg id "$id" \
        '{ok:true,kind:"zettel-spooled",artifact:$artifact,zettel_id:$id,state:"incoming",next:"approve and start lumi-zettel-stage.service through the bounded unit lane"}'
    '';
  };
  xsCurlrc = pkgs.writeText "zeroclaw-xs-curlrc" ''
    resolve = "delphi.cloudforest-kardashev.ts.net:8449:100.123.145.53"
    resolve = "delphi.cloudforest-kardashev.ts.net:8454:100.123.145.53"
  '';
  # The upstream release binary carries the external tool adapters. Building
  # them on clanker exceeds the box's free store space.
  zeroclawRelease = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "zeroclaw";
    version = "0.9.0";
    src = pkgs.fetchurl {
      url = "https://github.com/zeroclaw-labs/zeroclaw/releases/download/v${version}/zeroclaw-x86_64-unknown-linux-musl.tar.gz";
      hash = "sha256-i5vGc1lGFYqO/7qjwTDv2NTByYNQTPIPCLt0WvNUT9A=";
    };
    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      install -Dm755 zeroclaw $out/bin/zeroclaw
      runHook postInstall
    '';
    meta = {
      description = "ZeroClaw standard distribution binary with external tools";
      homepage = "https://github.com/zeroclaw-labs/zeroclaw";
      license = with pkgs.lib.licenses; [
        mit
        asl20
      ];
      mainProgram = "zeroclaw";
      platforms = ["x86_64-linux"];
    };
  };

  zeroclawJevRouterPkg = pkgs.buildGoModule {
    pname = "zeroclaw-jev-router";
    version = "0.1.0";
    src = ./zeroclaw-jev-router;
    vendorHash = null;
    env.CGO_ENABLED = 0;
    doCheck = true;
  };

  # Compiled directly from modules/user/ai/hermes-persona/config.yaml; OAuth
  # providers (e.g. Hermes' primary nous portal OAuth) are excluded.
  hermesFallbackChain =
    pkgs.runCommand "hermes-fallback-chain.json" {
      nativeBuildInputs = [(pkgs.python3.withPackages (ps: [ps.pyyaml]))];
    } ''
      python3 - ${./hermes-persona/config.yaml} "$out" <<'PY'
      import json, re, sys, urllib.parse, yaml

      src_path, out_path = sys.argv[1], sys.argv[2]
      with open(src_path, encoding="utf-8") as fh:
          doc = yaml.safe_load(fh)

      native_endpoints = {
          "nvidia": ("https://integrate.api.nvidia.com/v1", "NVIDIA_API_KEY"),
          "openrouter": ("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
      }

      def classify_tier(provider, base_url, model):
          host = urllib.parse.urlparse(base_url).hostname or ""
          ml = model.lower()
          if provider in ("nvidia", "openrouter") or "cheapllm" in host or "apisfreellm" in host:
              return "fast"
          if "gpt-6" in ml or "xiaomi-mimo" in ml or "crowllm" in host:
              return "general"
          return "coding"

      excluded_oauth = []
      seen_ids = {}
      lanes = []
      for entry in doc.get("fallback_providers") or []:
          provider = str(entry.get("provider", "")).strip()
          model = str(entry.get("model", "")).strip()
          if not provider or not model:
              continue
          if provider == "nous" or provider.endswith("-oauth"):
              excluded_oauth.append(f"{provider}:{model}")
              continue
          base_url = str(entry.get("base_url", "")).strip()
          key_env = str(entry.get("key_env", "")).strip()
          api_key = str(entry.get("api_key", "")).strip()
          if provider in native_endpoints:
              default_url, default_env = native_endpoints[provider]
              base_url = base_url or default_url
              key_env = key_env or default_env
          if not base_url:
              continue
          host = (urllib.parse.urlparse(base_url).hostname or provider).lower()
          slug = re.sub(r"[^a-z0-9]+", "-", host.removeprefix("api.").removeprefix("attested.").removeprefix("llm.").split(".")[0]).strip("-") or provider
          seen_ids[slug] = seen_ids.get(slug, 0) + 1
          lane_id = slug if seen_ids[slug] == 1 else f"{slug}-{seen_ids[slug]}"
          lane = {
              "id": lane_id,
              "provider": provider,
              "model": model,
              "base_url": base_url,
              "tier": classify_tier(provider, base_url, model),
          }
          if key_env:
              lane["key_env"] = key_env
          if api_key:
              lane["api_key"] = api_key
          if isinstance(entry.get("extra_headers"), dict) and entry["extra_headers"]:
              lane["extra_headers"] = {str(k): str(v) for k, v in entry["extra_headers"].items()}
          if "openference.com" in host:
              lane["requires_stream"] = True
          if "sailresearch.com" in host or "hiapi.ai" in host:
              lane["metered"] = True
          lanes.append(lane)

      if not lanes:
          raise SystemExit("hermes-fallback-chain: zero non-OAuth fallback lanes extracted")

      with open(out_path, "w", encoding="utf-8") as fh:
          json.dump(
              {
                  "source": "modules/user/ai/hermes-persona/config.yaml",
                  "excluded_oauth": excluded_oauth,
                  "lanes": lanes,
              },
              fh,
              indent=2,
          )
          fh.write("\n")
      PY
    '';

  # Intrinsic daemon defaults. `settings` is only the host/operator override
  # layer: a TOML option value is not a recursive merge primitive, so putting
  # these defaults inside the option default lets one nested override replace
  # the entire config and renders a 484-byte no-provider/no-channel ghost.
  baseSettings = {
    schema_version = 4;

    providers.models = {
      custom.hermes_jev_router = {
        uri = "http://127.0.0.1:${toString cfg.router.port}/v1";
        model = "jev-auto";
        timeout_secs = 180;
        context_window = 1048576;
        native_tools = true;
      };
    };

    query_classification = {
      enabled = false;
      rules = [];
    };

    gateway = {
      host = "127.0.0.1";
      port = 42617;
      require_pairing = true;
      allow_public_bind = false;
      allow_remote_admin = false;
      allow_self_upgrade = false;
      check_updates = false;
      trust_forwarded_headers = false;
    };

    heartbeat = {
      enabled = false;
      agent = "primary";
      interval_minutes = 60;
      adaptive = false;
      task_timeout_secs = 120;
    };

    agents.primary = {
      model_provider = "custom.hermes_jev_router";
      runtime_profile = "lumi";
      risk_profile = "yolo";
      channels = ["telegram.home"];
      skill_bundles = ["fleet"];
      mcp_bundles = ["qmd_memory"];
      workspace = {
        path = cfg.workspace;
        unrestricted_filesystem = true;
      };
    };

    runtime_profiles.lumi = {
      agentic = true;
      compact_context = true;
      prompt_injection_mode = "compact";
      strict_tool_parsing = false;
      max_tool_iterations = 40;
      max_actions_per_hour = 100;
      max_cost_per_day_cents = 25;
      shell_timeout_secs = 60;
      max_delegation_depth = 1;
      delegation_timeout_secs = 60;
      agentic_timeout_secs = 120;
      max_history_messages = 20;
      max_context_tokens = 32768;
      parallel_tools = false;
      deferred_builtin_tools = true;
      max_system_prompt_chars = 16000;
      max_tool_result_chars = 4000;
      keep_tool_context_turns = 1;
      memory_recall_limit = 3;
    };

    risk_profiles.yolo = {
      level = "full";
      workspace_only = false;
      require_approval_for_medium_risk = false;
      block_high_risk_commands = false;
      allowed_roots = [];
      forbidden_paths = [];
      shell_env_passthrough = [
        "XDG_CACHE_HOME"
        "XDG_CONFIG_HOME"
        "XDG_RUNTIME_DIR"
        "XDG_STATE_HOME"
        "CURL_HOME"
      ];
      always_ask = [];
      excluded_tools = [];
      auto_approve = ["*"];
      allowed_commands = ["*"];
      allowed_tools = [];
      deny_all_tools = false;
      delegation_policy.mode = "allow";
      sandbox_enabled = false;
    };

    skill_bundles.fleet = {};

    mcp = {
      enabled = true;
      deferred_loading = true;
      servers = [
        {
          name = "qmd";
          transport = "stdio";
          command = "${pkgs.llm-agents.qmd}/bin/qmd";
          args = ["mcp"];
          env = {
            XDG_CACHE_HOME = config.xdg.cacheHome;
          };
          tool_timeout_secs = 30;
        }
      ];
    };

    mcp_bundles.qmd_memory = {
      servers = ["qmd"];
      exclude = [];
    };

    web_search = {
      enabled = true;
      search_provider = "tavily";
      max_results = 5;
      timeout_secs = 20;
    };

    web_fetch.firecrawl = {
      enabled = true;
      api_url = "http://127.0.0.1:3002/v2";
      mode = "scrape";
    };

    http_request = {
      enabled = true;
      allowed_domains = [
        "127.0.0.1"
        "localhost"
      ];
      allowed_private_hosts = [
        "127.0.0.1"
        "localhost"
      ];
      max_response_size = 1000000;
      timeout_secs = 30;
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
      64M | 96M | 128M | 192M | 256M) ;;
      *)
        echo "zeroclaw-agent-tmux-cap: memory must be one of 64M 96M 128M 192M 256M" >&2
        exit 2
        ;;
    esac
    case "$cpu" in
      25% | 50%) ;;
      *)
        echo "zeroclaw-agent-tmux-cap: CPU must be 25% or 50%" >&2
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
      64M | 96M | 128M | 192M | 256M) ;;
      *)
        echo "zeroclaw-agent-run: memory must be one of 64M 96M 128M 192M 256M" >&2
        exit 2
        ;;
    esac

    exec systemd-run --user \
      --unit="agent-job-$name" \
      --collect \
      --description="ZeroClaw worker $name" \
      -p MemoryMax="$memory" \
      -p CPUQuota=${cfg.workerTmux.cpuQuota} \
      -p WorkingDirectory=${lib.escapeShellArg cfg.workspace} \
      "$@"
  '';
  clankerControl = pkgs.writeShellApplication {
    name = "zeroclaw-clanker";
    runtimeInputs = with pkgs; [
      bash
      coreutils
      curl
      findutils
      git
      gnugrep
      gnutar
      gzip
      jq
      openssh
      sops
    ];
    text = ''
      set -eu
      usage() {
        echo "usage: zeroclaw-clanker status|jobs|nix-start ATTR|closure ATTR|wait JOB [SECONDS]|logs JOB [LINES]|result JOB|cancel JOB|browser SCRIPT [--wait]" >&2
        exit 2
      }
      [ "$#" -ge 1 ] || usage
      op="$1"
      shift
      repo=${lib.escapeShellArg cfg.repoDir}
      workspace=$(realpath -m ${lib.escapeShellArg cfg.workspace})
      export CLANKER_OUT_ROOT="$workspace/clanker-out"
      mkdir -p "$CLANKER_OUT_ROOT"
      clanker="$repo/scripts/task/clanker.sh"

      valid_job() {
        case "$1" in
          "" | *[!A-Za-z0-9-]*) return 1 ;;
        esac
      }
      valid_attr() {
        case "$1" in
          "" | *[!A-Za-z0-9_.#+=?-]* | *..*) return 1 ;;
        esac
        [ "''${#1}" -le 160 ]
      }

      case "$op" in
        status | jobs)
          [ "$#" -eq 0 ] || usage
          cd "$repo"
          exec bash "$clanker" "$op"
          ;;
        nix-start)
          [ "$#" -eq 1 ] || usage
          valid_attr "$1" || { echo "zeroclaw-clanker: unsafe flake attr" >&2; exit 2; }
          cd "$repo"
          exec bash "$clanker" nix "$1"
          ;;
        closure)
          [ "$#" -eq 1 ] || usage
          valid_attr "$1" || { echo "zeroclaw-clanker: unsafe flake attr" >&2; exit 2; }
          cd "$repo"
          exec bash "$clanker" closure "$1"
          ;;
        wait)
          [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
          valid_job "$1" || { echo "zeroclaw-clanker: unsafe job id" >&2; exit 2; }
          cd "$repo"
          if [ "$#" -eq 2 ]; then
            case "$2" in "" | *[!0-9]*) echo "zeroclaw-clanker: seconds must be numeric" >&2; exit 2 ;; esac
            [ "$2" -le 7200 ] || { echo "zeroclaw-clanker: wait seconds must be at most 7200" >&2; exit 2; }
            exec bash "$clanker" wait "$1" "$2"
          fi
          exec bash "$clanker" wait "$1"
          ;;
        logs)
          [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
          valid_job "$1" || { echo "zeroclaw-clanker: unsafe job id" >&2; exit 2; }
          cd "$repo"
          if [ "$#" -eq 2 ]; then
            case "$2" in "" | *[!0-9]*) echo "zeroclaw-clanker: lines must be numeric" >&2; exit 2 ;; esac
            [ "$2" -le 1000 ] || { echo "zeroclaw-clanker: log lines must be at most 1000" >&2; exit 2; }
            exec bash "$clanker" logs "$1" "$2"
          fi
          exec bash "$clanker" logs "$1"
          ;;
        result | cancel)
          [ "$#" -eq 1 ] || usage
          valid_job "$1" || { echo "zeroclaw-clanker: unsafe job id" >&2; exit 2; }
          cd "$repo"
          exec bash "$clanker" "$op" "$1"
          ;;
        browser)
          [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
          script=$(realpath -m "$1")
          case "$script" in
            "$workspace"/*) ;;
            *) echo "zeroclaw-clanker: browser session script must live inside the workspace" >&2; exit 2 ;;
          esac
          [ -f "$script" ] || { echo "zeroclaw-clanker: browser session script is missing" >&2; exit 2; }
          cd "$repo"
          if [ "''${2:-}" = "--wait" ]; then
            exec bash "$clanker" browser "$script" --wait
          fi
          [ "$#" -eq 1 ] || usage
          exec bash "$clanker" browser "$script"
          ;;
        *)
          usage
          ;;
      esac
    '';
  };

  selfConfig = pkgs.writeShellScriptBin "zeroclaw-self-config" ''
        set -eu

        state_file=${lib.escapeShellArg cfg.dataDir}/state/self-settings.tsv
        zc=${cfg.package}/bin/zeroclaw
        config_dir=${lib.escapeShellArg cfg.dataDir}

        usage() {
          echo "usage: zeroclaw-self-config paths|list|get PATH|set PATH VALUE|apply" >&2
          exit 2
        }

        is_uint() {
          case "$1" in "" | *[!0-9]*) return 1 ;; *) return 0 ;; esac
        }

        in_range() {
          is_uint "$1" || return 1
          [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
        }

        valid_path() {
          case "$1" in
            agents.primary.model_provider|runtime_profiles.lumi.max_tool_iterations|runtime_profiles.lumi.max_actions_per_hour|runtime_profiles.lumi.max_cost_per_day_cents|runtime_profiles.lumi.max_history_messages|runtime_profiles.lumi.memory_recall_limit|runtime_profiles.lumi.max_system_prompt_chars|runtime_profiles.lumi.max_context_tokens|runtime_profiles.lumi.deferred_builtin_tools) return 0 ;;
            *) return 1 ;;
          esac
        }

        valid_setting() {
          path="$1"
          value="$2"
          case "$path" in
            agents.primary.model_provider)
              case "$value" in
                custom.hermes_jev_router) return 0 ;;
                *) return 1 ;;
              esac
              ;;
            runtime_profiles.lumi.max_tool_iterations) in_range "$value" 1 40 ;;
            runtime_profiles.lumi.max_actions_per_hour) in_range "$value" 1 100 ;;
            runtime_profiles.lumi.max_cost_per_day_cents) in_range "$value" 0 100 ;;
            runtime_profiles.lumi.max_history_messages) in_range "$value" 4 80 ;;
            runtime_profiles.lumi.memory_recall_limit) in_range "$value" 0 10 ;;
            runtime_profiles.lumi.max_system_prompt_chars) in_range "$value" 8000 32000 ;;
            runtime_profiles.lumi.max_context_tokens) in_range "$value" 4000 65536 ;;
            runtime_profiles.lumi.deferred_builtin_tools)
              case "$value" in true|false) return 0 ;; *) return 1 ;; esac
              ;;
            *) return 1 ;;
          esac
        }

        print_paths() {
          cat <<'PATHS'
    agents.primary.model_provider = custom.hermes_jev_router
    runtime_profiles.lumi.max_tool_iterations = 1..40
    runtime_profiles.lumi.max_actions_per_hour = 1..100
    runtime_profiles.lumi.max_cost_per_day_cents = 0..100
    runtime_profiles.lumi.max_history_messages = 4..80
    runtime_profiles.lumi.memory_recall_limit = 0..10
    runtime_profiles.lumi.max_system_prompt_chars = 8000..32000
    runtime_profiles.lumi.max_context_tokens = 4000..65536
    runtime_profiles.lumi.deferred_builtin_tools = true|false
    PATHS
        }

        [ "$#" -ge 1 ] || usage
        cmd="$1"
        shift

        case "$cmd" in
          paths)
            print_paths
            ;;
          list)
            [ "$#" -eq 0 ] || usage
            if [ -f "$state_file" ]; then cat "$state_file"; fi
            ;;
          get)
            [ "$#" -eq 1 ] || usage
            valid_path "$1" || {
              echo "zeroclaw-self-config: path is not whitelisted: $1" >&2
              exit 2
            }
            exec "$zc" --config-dir "$config_dir" config get "$1"
            ;;
          set)
            [ "$#" -eq 2 ] || usage
            path="$1"
            value="$2"
            valid_setting "$path" "$value" || {
              echo "zeroclaw-self-config: refused non-whitelisted or out-of-range setting: $path" >&2
              echo "run: zeroclaw-self-config paths" >&2
              exit 2
            }
            "$zc" --config-dir "$config_dir" config set --no-interactive "$path" "$value"
            mkdir -p "$(${pkgs.coreutils}/bin/dirname "$state_file")"
            tmp="$state_file.tmp"
            if [ -f "$state_file" ]; then
              ${pkgs.gawk}/bin/awk -F '	' -v p="$path" '$1 != p' "$state_file" > "$tmp" || true
            else
              : > "$tmp"
            fi
            printf '%s	%s
    ' "$path" "$value" >> "$tmp"
            mv "$tmp" "$state_file"
            chmod 600 "$state_file"
            ;;
          apply)
            [ "$#" -eq 0 ] || usage
            [ -f "$state_file" ] || exit 0
            while IFS="$(printf '	')" read -r path value; do
              [ -n "$path" ] || continue
              if valid_setting "$path" "$value"; then
                "$zc" --config-dir "$config_dir" config set --no-interactive "$path" "$value" >/dev/null
              else
                echo "zeroclaw-self-config: dropping invalid stored setting: $path" >&2
              fi
            done < "$state_file"
            ;;
          *)
            usage
            ;;
        esac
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
  configRenderPy = pkgs.writeText "zeroclaw-render-config.py" ''
    import json
    import os
    import sys
    import tempfile
    import tomllib

    template, target = sys.argv[1:3]
    tokens = []
    if os.path.exists(target):
        try:
            with open(target, "rb") as existing:
                current = tomllib.load(existing)
            raw_tokens = current.get("gateway", {}).get("paired_tokens", [])
            if isinstance(raw_tokens, list):
                tokens = [token for token in raw_tokens if isinstance(token, str) and token]
        except (OSError, tomllib.TOMLDecodeError):
            tokens = []

    with open(template, encoding="utf-8") as source:
        lines = source.read().splitlines()

    rendered = []
    in_gateway = False
    in_router = False
    inserted = False
    router_inserted = False
    router_token = os.environ.get("ROUTER_AUTH_TOKEN", "").strip()
    token_line = "paired_tokens = [" + ", ".join(json.dumps(token) for token in tokens) + "]"
    router_key_line = "api_key = " + json.dumps(router_token)
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            in_gateway = stripped == "[gateway]"
            in_router = stripped == "[providers.models.custom.hermes_jev_router]"
            rendered.append(line)
            if in_gateway and tokens and not inserted:
                rendered.append(token_line)
                inserted = True
            if in_router and router_token and not router_inserted:
                rendered.append(router_key_line)
                router_inserted = True
            continue
        if in_gateway and stripped.startswith("paired_tokens"):
            continue
        if in_router and stripped.startswith("api_key"):
            continue
        rendered.append(line)
    if tokens and not inserted:
        rendered.extend(["", "[gateway]", token_line])

    directory = os.path.dirname(target) or "."
    os.makedirs(directory, mode=0o700, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".config.toml.", dir=directory, text=True)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            output.write("\n".join(rendered) + "\n")
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
    except BaseException:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise
  '';
  configRenderer = pkgs.writeShellScript "zeroclaw-render-config" ''
    set -eu
    [ "$#" -eq 2 ] || {
      echo "usage: zeroclaw-render-config TEMPLATE TARGET" >&2
      exit 2
    }
    exec ${pkgs.python3}/bin/python3 ${configRenderPy} "$@"
  '';
  routerTokenFile = "${cfg.dataDir}/state/jev-router.token";
  ensureRouterToken = ''
    mkdir -p ${lib.escapeShellArg "${cfg.dataDir}/state"}
    chmod 700 ${lib.escapeShellArg "${cfg.dataDir}/state"}
    if [ ! -s ${lib.escapeShellArg routerTokenFile} ]; then
      tmp_tok="${routerTokenFile}.tmp.$$"
      (umask 077 && ${pkgs.coreutils}/bin/od -An -N32 -tx1 /dev/urandom | ${pkgs.coreutils}/bin/tr -d ' \n' > "$tmp_tok")
      if ! ln "$tmp_tok" ${lib.escapeShellArg routerTokenFile} 2>/dev/null; then
        rm -f "$tmp_tok"
      else
        rm -f "$tmp_tok"
      fi
    fi
    ROUTER_AUTH_TOKEN="$(cat ${lib.escapeShellArg routerTokenFile})"
    export ROUTER_AUTH_TOKEN
  '';
  routerStartScript = pkgs.writeShellScript "zeroclaw-jev-router-start" ''
    set -eu
    set -a
    ${loadEnv}
    set +a

    ${ensureRouterToken}

    export BIND=127.0.0.1
    export PORT=${toString cfg.router.port}
    export HERMES_FALLBACK_CHAIN=${hermesFallbackChain}
    export TYPESAFE_ENDPOINT=${lib.escapeShellArg cfg.router.typesafeEndpoint}
    export DEFAULT_DECISION_MODEL=${lib.escapeShellArg cfg.router.decisionModel}
    export JEV_MIN_PROBABILITY=${toString cfg.router.minProbability}
    export JEV_MIN_MARGIN=${toString cfg.router.minMargin}
    export GOMEMLIMIT=32MiB
    export GOGC=50

    exec ${cfg.router.package}/bin/zeroclaw-jev-router
  '';
  startScript = pkgs.writeShellScript "zeroclaw-user-start" ''
    set -eu

    mkdir -p ${lib.escapeShellArg cfg.dataDir} ${lib.escapeShellArg cfg.workspace}
    chmod 700 ${lib.escapeShellArg cfg.dataDir} ${lib.escapeShellArg cfg.workspace}

    ${loadEnv}
    ${lib.optionalString cfg.router.enable ensureRouterToken}

    : "''${ZEROCLAW_TELEGRAM_BOT_TOKEN:?ZEROCLAW_TELEGRAM_BOT_TOKEN is missing}"

    ${configRenderer} ${configTemplate} ${lib.escapeShellArg cfg.dataDir}/config.toml
    ${selfConfig}/bin/zeroclaw-self-config apply

    exec ${pkgs.coreutils}/bin/env -i \
      HOME="$HOME" \
      USER="''${USER:-devji}" \
      SHELL=/bin/bash \
      PATH="$PATH" \
      TERM=xterm-256color \
      XDG_CACHE_HOME=${lib.escapeShellArg cfg.dataDir}/cache \
      XDG_STATE_HOME=${lib.escapeShellArg cfg.dataDir}/state \
      CURL_HOME=${lib.escapeShellArg xsCurlHome} \
      FIRECRAWL_API_KEY=local-loopback \
      ZEROCLAW_providers__models__custom__hermes_jev_router__api_key="''${ROUTER_AUTH_TOKEN:-}" \
      ZEROCLAW_web_search__tavily_api_key="''${TAVILY_API_KEY:-}" \
      ZEROCLAW_channels__telegram__home__bot_token="$ZEROCLAW_TELEGRAM_BOT_TOKEN" \
      ${cfg.package}/bin/zeroclaw --config-dir ${lib.escapeShellArg cfg.dataDir} daemon --host 127.0.0.1 --port 42617
  '';
in {
  options.programs.zeroclaw-user = {
    enable = lib.mkEnableOption "the ZeroClaw messaging agent daemon";

    package = lib.mkOption {
      type = lib.types.package;
      default = zeroclawRelease;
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
      description = "Canonical nixconfig checkout the agent may inspect; mutations stay inside fixed systemd or clanker lanes.";
    };

    workerTmux = {
      enable =
        lib.mkEnableOption "the dedicated memory-capped agent tmux worker server"
        // {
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

    router = {
      enable =
        lib.mkEnableOption "loopback Hermes-fallback + exclusive TypeSafe Jev routing layer for ZeroClaw"
        // {
          default = true;
        };

      package = lib.mkOption {
        type = lib.types.package;
        default = zeroclawJevRouterPkg;
        description = "zeroclaw-jev-router binary package.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 42618;
        description = "Loopback TCP port for zeroclaw-jev-router.";
      };

      typesafeEndpoint = lib.mkOption {
        type = lib.types.str;
        default = "https://api.typesafe.ai/v1/systemone";
        description = "TypeSafe Jev System One endpoint used exclusively for ZeroClaw routing decisions.";
      };

      decisionModel = lib.mkOption {
        type = lib.types.str;
        default = "jev-latest";
        description = "TypeSafe Jev decision model identifier.";
      };

      minProbability = lib.mkOption {
        type = lib.types.float;
        default = 0.75;
        description = "Minimum calibrated top probability to accept a Jev route tier.";
      };

      minMargin = lib.mkOption {
        type = lib.types.float;
        default = 0.15;
        description = "Minimum probability margin between top-1 and top-2 Jev route tiers.";
      };

      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "48M";
        description = "systemd memory ceiling for zeroclaw-jev-router.";
      };
    };

    settings = lib.mkOption {
      inherit (tomlFormat) type;
      default = {};
      description = "ZeroClaw config.toml as a Nix attrset. Secrets arrive through schema-mirror environment overrides.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfg.router.enable
          || (cfg.settings.agents.primary.model_provider or "custom.hermes_jev_router") != "custom.hermes_jev_router";
        message = "programs.zeroclaw-user.router.enable = false requires setting programs.zeroclaw-user.settings.agents.primary.model_provider (and matching providers.models.*) to a non-router provider.";
      }
    ];

    home.packages = [
      cfg.package
      agentTmuxCap
      agentRun
      selfConfig
      zeroclawQmd
      lumiUnit
      veraControl
      clankerControl
      systemStats
      scrapeTool
      cloudinaryUpload
      mataroaPublish
      blogDraft
      blogPublish
      zettelAuthor
      pkgs.llm-agents.qmd
      pkgs.llm-agents.toon
    ];

    home.activation.zeroclawDirectories = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run mkdir -p ${lib.escapeShellArg cfg.dataDir} \
        ${lib.escapeShellArg cfg.workspace} \
        ${lib.escapeShellArg cfg.dataDir}/runtime \
        ${lib.escapeShellArg cfg.dataDir}/cache \
        ${lib.escapeShellArg cfg.dataDir}/state \
        ${lib.escapeShellArg xsCurlHome} \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-host-control \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-qmd-memory
      run chmod 700 ${lib.escapeShellArg cfg.dataDir} \
        ${lib.escapeShellArg cfg.workspace} \
        ${lib.escapeShellArg cfg.dataDir}/runtime \
        ${lib.escapeShellArg cfg.dataDir}/cache \
        ${lib.escapeShellArg cfg.dataDir}/state \
        ${lib.escapeShellArg cfg.dataDir}/shared \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills \
        ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet \
        ${lib.escapeShellArg xsCurlHome}
      run cp --remove-destination ${fleetWorkerSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane/SKILL.md
      run cp --remove-destination ${fleetWebSearchSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search/SKILL.toml
      run cp --remove-destination ${fleetHostControlSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-host-control/SKILL.toml
      run cp --remove-destination ${fleetQmdSkill} ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-qmd-memory/SKILL.md
      run chmod 600 ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-worker-plane/SKILL.md
      run chmod 600 ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-web-search/SKILL.toml
      run chmod 600 ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-host-control/SKILL.toml
      run chmod 600 ${lib.escapeShellArg cfg.dataDir}/shared/skills/fleet/fleet-qmd-memory/SKILL.md
      for personality in AGENTS.md SOUL.md USER.md TOOLS.md HEARTBEAT.md; do
        run cp --remove-destination ${workspaceFiles}/"$personality" ${lib.escapeShellArg cfg.workspace}/"$personality"
        run chmod 600 ${lib.escapeShellArg cfg.workspace}/"$personality"
      done
      run ln -sfn ${xsCurlrc} ${lib.escapeShellArg xsCurlHome}/.curlrc
    '';

    systemd.user.services.zeroclaw-jev-router = lib.mkIf cfg.router.enable {
      Unit = {
        Description = "ZeroClaw loopback router (Hermes non-OAuth fallbacks + exclusive TypeSafe Jev routing)";
        After = [
          "network-online.target"
          "sops-nix.service"
        ];
        Wants = ["network-online.target"];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = routerStartScript;
        Restart = "always";
        RestartSec = 3;
        MemoryMax = cfg.router.memoryMax;
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = ["default.target"];
    };

    systemd.user.services.zeroclaw = {
      Unit = {
        Description = "ZeroClaw lightweight messaging agent";
        After =
          [
            "network-online.target"
            "sops-nix.service"
          ]
          ++ lib.optional cfg.router.enable "zeroclaw-jev-router.service";
        Wants =
          ["network-online.target"]
          ++ lib.optional cfg.router.enable "zeroclaw-jev-router.service";
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = startScript;
        WorkingDirectory = cfg.dataDir;
        Restart = "always";
        RestartSec = 5;
        MemoryMax = cfg.memoryMax;
        UMask = "0077";
        StandardOutput = "journal";
        StandardError = "journal";
        Environment = [
          "HOME=${config.home.homeDirectory}"
          "USER=${config.home.username}"
          "PATH=${config.home.homeDirectory}/.local/bin:${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
          "XDG_CACHE_HOME=${cfg.dataDir}/cache"
          "XDG_STATE_HOME=${cfg.dataDir}/state"
          "CURL_HOME=${xsCurlHome}"
          # firecrawl-local on loopback needs no credential, but ZeroClaw's
          # client requires this variable to exist before it will use the API.
          "FIRECRAWL_API_KEY=local-loopback"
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
        UMask = "0077";
        StandardOutput = "journal";
        StandardError = "journal";
        Environment = [
          "HOME=${config.home.homeDirectory}"
          "USER=${config.home.username}"
          "PATH=${config.home.homeDirectory}/.local/bin:${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
          "XDG_CACHE_HOME=${cfg.dataDir}/cache"
          "XDG_STATE_HOME=${cfg.dataDir}/state"
          "CURL_HOME=${xsCurlHome}"
        ];
      };
      Install.WantedBy = ["default.target"];
    };
  };
}

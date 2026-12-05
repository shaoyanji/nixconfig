# lumi — Debian 12 NAT VPS in Dallas (x86_64, 961 MiB RAM, 35 GiB ext4):
# standalone Home Manager profile (`roles.lean` + `sops`) over Debian 12 + Nix + Tailscale.
# Imperative Debian edge, deliberately outside this HM closure:
#   unit:  /etc/systemd/system/cloudflared-lumi.service
#   drop-in: /etc/systemd/system/cloudflared-lumi.service.d/hardening.conf
#   token: /etc/cloudflared/lumi.env (environment only, never argv)
# cloudflared forwards lumi.bountystash.com to Traefik on 127.0.0.1:8080; proxy/backend are user services.
{
  config,
  lib,
  pkgs,
  ...
}: let
  lumiControl = pkgs.writeShellApplication {
    name = "lumi-control";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gawk
      gh
      git
      gnugrep
      go-task
      gnutar
      gzip
      home-manager
      jq
      llm-agents.qmd
      nix
      openssh
      procps
      sops
      systemd
      tailscale
    ];
    text = builtins.readFile ../scripts/task/lumi-control.sh;
  };

  zettelPython = pkgs.python3.withPackages (ps: [
    ps.pyyaml
    ps.pytest
  ]);

  pushGuard = pkgs.writeShellApplication {
    name = "push-guard.sh";
    runtimeInputs = with pkgs; [
      gawk
      git
    ];
    text = builtins.readFile ../scripts/task/push-guard.sh;
  };

  zettelLaneUnwrapped = pkgs.writeShellApplication {
    name = "lumi-zettel-lane";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk
      git
      gnugrep
      gnused
      jq
      just
      mdq
      openssh
      uv
      zettelPython
    ];
    text = builtins.readFile ../scripts/task/lumi-zettel-lane.sh;
  };

  zettelLane = pkgs.symlinkJoin {
    name = "lumi-zettel-lane";
    paths = [
      zettelLaneUnwrapped
      pushGuard
    ];
  };

  maintenanceLaneEnvironment = [
    "HOME=${config.home.homeDirectory}"
    "PATH=${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
  ];

  zettelStageRun = pkgs.writeShellApplication {
    name = "lumi-zettel-stage-run";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      zettelLane
    ];
    text = ''
      set -u
      spool=${lib.escapeShellArg "${config.programs.zeroclaw-user.workspace}/zettel-spool"}
      mkdir -p "$spool/incoming" "$spool/work" "$spool/ready" "$spool/state"
      packet=$(find "$spool/incoming" -maxdepth 1 -type f -name '*.json' -printf '%T@ %p\n' 2>/dev/null | sort -n | head -1 | cut -d' ' -f2-)
      [ -n "$packet" ] || {
        echo "lumi-zettel-stage: no incoming zettel packet"
        exit 0
      }
      rc=0
      ${zettelLane}/bin/lumi-zettel-lane stage "$packet" || rc=$?
      mv -f "$packet" "$packet.submitted"
      exit "$rc"
    '';
  };

  zettelPublishRun = pkgs.writeShellApplication {
    name = "lumi-zettel-publish-run";
    runtimeInputs = with pkgs; [
      coreutils
      zettelLane
    ];
    text = ''
      set -eu
      spool=${lib.escapeShellArg "${config.programs.zeroclaw-user.workspace}/zettel-spool"}
      mkdir -p "$spool/ready" "$spool/published"
      count=$(find "$spool/ready" -maxdepth 1 -type f -name '*.patch' | wc -l)
      [ "$count" -eq 1 ] || {
        echo "lumi-zettel-publish: expected exactly one reviewed ready patch, found $count" >&2
        exit 1
      }
      patch=$(find "$spool/ready" -maxdepth 1 -type f -name '*.patch' | head -1)
      id=$(basename "$patch" .patch)
      packet="$spool/work/$id.json"
      [ -f "$packet" ] || {
        echo "lumi-zettel-publish: missing staged packet $packet" >&2
        exit 1
      }
      ${zettelLane}/bin/lumi-zettel-lane publish "$packet"
      for f in "$spool/ready/$id".*; do
        [ -e "$f" ] || continue
        mv -f "$f" "$spool/published/"
      done
    '';
  };
in {
  # the sudo lane scripts/task/lumi-control.sh renders is pinned live by an operator act, by design — losing it fails frieren's 02:30 pull closed at sudo; a missing snapshot is the only signal.
  assertions = [
    {
      assertion =
        lib.hasInfix
        "/usr/bin/tar -cz -C / --ignore-failed-read etc/nix etc/cloudflared etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub var/lib/tailscale home/devji/.zeroclaw home/devji/vaults/personal home/devji/.config home/devji/.ssh/authorized_keys"
        (builtins.readFile ../scripts/task/lumi-control.sh);
      message = "lumi-control sudoers-spec no longer grants the tar lane frieren's 02:30 offsite pull runs — the grant must cover exactly the pinned path list";
    }
  ];

  programs.home-manager.enable = true;

  # A 961 MiB host cannot absorb checks:quick's otherwise unbounded dependency
  # fan-out. This taskrc is host policy, not a repo-wide default: dependencies
  # still run in parallel on larger fleet machines.
  home.file.".taskrc.yml".text = ''
    concurrency: 1
  '';

  home.activation.lumiSystemDocumentationBackup = lib.hm.dag.entryBefore ["linkGeneration"] ''
    if [ -e "$HOME/SYSTEM.md" ] && [ ! -L "$HOME/SYSTEM.md" ]; then
      backup="$HOME/SYSTEM.md.pre-nix-$(date +%Y%m%d%H%M%S)"
      $DRY_RUN_CMD mv "$HOME/SYSTEM.md" "$backup"
    fi
  '';

  home.file."SYSTEM.md".text = ''
    # lumi system contract

    lumi is a one-vCPU Debian 12 VPS with about 961 MiB RAM. It is an autonomous worker node, not a build host. Nix compilation and browser-heavy work belong on clanker; local mutation belongs in the fixed task/systemd lanes below.

    ## Control plane

    - `task lumi:status` — host, repo, agent, endpoint and memory state.
    - `task lumi:debian:status` — Debian packages, security state, tunnels, sudo/gh preflight and failed system units.
    - `task lumi:hm:status` — Home Manager checkout and generation state.
    - `task lumi:hm:switch` — clanker-build and activate the current clean checkout.
    - `task lumi:hm:update` — fast-forward origin/main, clanker-build and activate; the daily timer runs this lane.
    - `task lumi:hm:gc` — manual bounded generation/store retention after checking rollback needs.
    - `task lumi:vault:sync` and `task lumi:qmd:index` — canonical vault plus qmd memory refresh.
    - `task lumi:maintenance:report` — combined agent and Debian report.

    ## Status sweep — 2026-11-29

    Measured after the sweep: root filesystem 33 GiB with 11 GiB used and 21 GiB free (35% used); inode use fell to 17%. `/nix` is 4.9 GiB, `/home` 1.2 GiB, `/usr` 2.0 GiB, `/tmp` 409 MiB, `/var` 242 MiB and `/boot` 108 MiB. Before remediation the root filesystem had only 5.9 GiB free and 77% inode use.

    The Nix sweep found 3,641 already-unreachable store paths. `nix-collect-garbage` deleted them and reported 10.4 GiB freed; root filesystem availability rose from 5.9 GiB to 20 GiB before apt cleanup. `apt-get clean` then removed roughly 389 MiB of downloaded `.deb` archives, leaving availability at 21 GiB. No system or user systemd units were failed, apt had zero upgradable packages, Tailscale/cloudflared/ssh were active, and both ZeroClaw and firecrawl loopback health endpoints answered.

    The follow-up audit found why `/nix` regrew to 6.7 GiB: the root-run collector cannot see devji's XDG profiles, so 34 Home Manager generations and 51 ordinary user-profile generations remained live GC roots. The corrected cleanup did not expire any generation because all generations were still inside the three-day rollback window, but it removed 75 unreachable paths. `/nix` then measured 6.0 GiB, root filesystem use fell to 12 GiB used with 19 GiB free (39%), and inode use fell to 18%. The collector reported 238.3 MiB freed and 67.7 MiB of hard-link savings.

    Remaining large non-Nix consumers are deliberate or need operator decisions rather than blind deletion: `/tmp/zc-upstream-test` 156 MiB and `/tmp/zeroclaw-src` 123 MiB are disposable-looking test trees but were left in place because they may be active agent evidence; Devin's `sessions.db` is 253 MiB of session state; the Devin binary is 251 MiB; the qmd `.ipull` model file has a 1.2 GiB apparent size but only 46 MiB allocated because it is sparse.

    ## Nix store maintenance

    Aggressive store hygiene is split between the imperative Debian layer that owns the daemon and the declarative user layer that owns devji's XDG profiles:

    - `/etc/nix/nix.conf` keeps `max-jobs = 0` and `builders =`, and now sets `auto-optimise-store = true`, `min-free = 2147483648` and `max-free = 5368709120`. The daemon was restarted and is active.
    - `/etc/systemd/system/nix-gc-weekly.service.d/10-aggressive.conf` changes the existing collector to `nix-collect-garbage --delete-older-than 3d`. The unit name still says weekly for compatibility, but the timer drop-in makes it daily at 01:15 with a 15 minute jitter. A root dry-run proves this lane scans only root-owned profiles, so it is not sufficient for Home Manager.
    - `lumi-home-manager-gc.timer` covers the user profiles the root collector cannot see. It runs `lumi-control hm-gc` daily at 01:35 with a 10 minute jitter, expires Home Manager and ordinary user-profile generations outside the three-day rollback window, then collects unreachable paths. `task lumi:hm:gc` starts the same bounded systemd lane; use it only after checking whether a newer generation has proven itself.
    - `/etc/systemd/system/nix-optimise-weekly.service` and `.timer` run `nix-store --optimise` Sundays at 01:50 with a 15 minute jitter, idle I/O priority, `MemoryMax=384M`, and a wait for any active GC service. The first scheduled optimisation is 2026-12-06.
    - Home Manager generations are rollback state. The automatic three-day retention is intentionally shorter than the old weekly seven-day retention but still leaves a same-week rollback window.

    ## Debian large-package reassessment

    | Package/group | Installed size | 2026-11-29 assessment |
    | :--- | ---: | :--- |
    | `linux-image-6.1.0-28-amd64` + `linux-image-6.1.0-57-amd64` | about 790 MiB | Keep for now. The host is still running 6.1.0-28 from the 2026-11-27 boot while 6.1.0-57 is installed. Reboot when planned, prove ssh/Tailscale/cloudflared, then let the old image become an autoremove candidate. |
    | `build-essential`, gcc/g++ toolchain and 6.1.0-28 headers | about 270 MiB or more | Probably unnecessary: this VPS has `max-jobs = 0`, must not compile locally, and has no dkms/out-of-tree module packages installed. They are manual packages, so removal is an operator decision, not part of this sweep. |
    | `tailscale` | 74.7 MiB | Necessary for mesh access and inbound management; keep. |
    | `cloudflared` | 38.5 MiB | Necessary public ingress for `lumi.bountystash.com`; keep. |
    | `intel-microcode` | 20.4 MiB | Questionable value inside a KVM guest, but small and part of the Debian boot security posture; reassess only after the kernel reboot decision. |
    | `vim-runtime`, `libicu72`, locales, perl/python locale data | tens of MiB each | Useful base-system or dependency surface, not worth risk while disk headroom is 21 GiB. |

    ## Backup lane

    A scoped pull backup from frieren is implemented; a full-disk image backup is not a good fit. Do not back up `/nix/store`, apt archives, `/tmp` scratch, or ordinary git checkouts: those are reproducible or replaceable. The valuable set is small: `~/.zeroclaw` 3.8 MiB, `~/vaults/personal` 9.2 MiB, `~/.config` including sops material under 1 MiB, `/etc/nix`, `/etc/cloudflared`, ssh host keys, custom systemd units and Tailscale state — roughly 15-20 MiB before compression. Including Devin's 253 MiB `sessions.db` is optional continuity state, not required for rebuilding the host.

    Even without deduplication, thirty days of critical-state snapshots would be well under 1 GiB; including the Devin session database would be under 8 GiB before compression or deduplication. The lane is landed (2026-12-02): frieren's `restic-backups-lumi-offsite` unit pulls a tar stream over Tailscale/ssh at 02:30 daily with the already-authorized `hermes-hosted-2026-12-04` key, staging only in tmpfs `/run/lumi-pull` — never a plaintext mirror at rest — and writes encrypted snapshots to `sftp:devji@192.168.3.92:/volume1/backup/lumi/restic` on BurgerNAS, the durable off-VM repository, ahead of the 02:45 job inside the same wake window. The pinned sudo tar command is exactly the one `lumi-control sudoers-spec` renders. Remaining operator preflight: run `lumi-control sudoers-apply` on lumi so the pin is live, confirm frieren's key still authenticates, and complete one restore drill.

    ## Resident agent boundary

    ZeroClaw is the resident Telegram agent. Its writable state is `~/.zeroclaw`; the canonical nixconfig checkout is read-only inspection context. Durable mutation goes through fixed systemd or clanker lanes, never direct shell improvisation. `zeroclaw-self-config` owns whitelisted runtime settings. `zeroclaw-qmd` is the read/query memory lane and shares the user qmd cache. Scraping uses firecrawl-local first and clanker browser offload for JavaScript pages. Cloudinary, blog and zettel helpers operate only on workspace artifacts; publication requires explicit operator approval.

    ## Maintenance invariants

    Keep `max-jobs = 0`; do not compile locally. Keep the checkout on clean `main`. Treat service liveness as insufficient proof: verify endpoints and actual tool artifacts. The vault remote is `shaoyanji/Obsidian-Git-Sync`, branch `main`. Home Manager generations are rollback state; do not collect them while a rollback may still be needed.

    This file is Home Manager-managed. Operational state is measured through the task control plane rather than hand-editing this document.
  '';

  home.packages = [
    pkgs.traefik
    pkgs.darkhttpd
    pkgs.bubblewrap
    pkgs.deadnix
    pkgs.statix
    pkgs.llm-agents.qmd
    lumiControl
    zettelLane
  ];

  home.activation.lumiSshDirectory = lib.hm.dag.entryBefore ["linkGeneration"] ''
    $DRY_RUN_CMD mkdir -p "$HOME/.ssh"
    $DRY_RUN_CMD chmod 700 "$HOME/.ssh"
  '';

  home.activation.lumiAuthorizedKeysCopy = lib.hm.dag.entryAfter ["linkGeneration"] ''
    if [ -e "$HOME/.ssh/authorized_keys" ]; then
      tmp="$HOME/.ssh/.authorized_keys.copy.$$"
      $DRY_RUN_CMD cp -L "$HOME/.ssh/authorized_keys" "$tmp"
      $DRY_RUN_CMD chmod 600 "$tmp"
      $DRY_RUN_CMD mv -f "$tmp" "$HOME/.ssh/authorized_keys"
    fi
  '';

  home.file.".ssh/authorized_keys" = {
    text = (lib.concatStringsSep "\n" config.ssh.authorizedKeys.keys) + "\n";
    force = true;
  };

  # ZeroClaw deliberately redirects XDG_CACHE_HOME into ~/.zeroclaw/cache, while
  # the systemd memory lane indexes the shared ~/.cache/qmd database. Bridge
  # exactly that one cache directory so both lanes open the same SQLite file
  # without making the agent's whole cache namespace global. A pre-bridge
  # private qmd directory is derived cache, but preserve it when it is the only
  # copy: move it into the shared location rather than making the small host
  # reindex. Refuse only the ambiguous case where both caches are nonempty.
  home.activation.lumiQmdSharedCache = lib.hm.dag.entryAfter ["zeroclawDirectories"] ''
    qmd_target=${lib.escapeShellArg "${config.xdg.cacheHome}/qmd"}
    qmd_link=${lib.escapeShellArg "${config.programs.zeroclaw-user.dataDir}/cache/qmd"}
    run mkdir -p "$qmd_target"
    if [ -L "$qmd_link" ]; then
      actual=$(readlink "$qmd_link")
      if [ "$actual" != "$qmd_target" ]; then
        echo "lumi: $qmd_link points at $actual, not $qmd_target" >&2
        exit 1
      fi
    elif [ -d "$qmd_link" ]; then
      if [ -z "$(ls -A "$qmd_link")" ]; then
        run rmdir "$qmd_link"
      elif [ -z "$(ls -A "$qmd_target")" ]; then
        run rmdir "$qmd_target"
        run mv "$qmd_link" "$qmd_target"
      else
        echo "lumi: both $qmd_link and $qmd_target are nonempty; refusing to merge qmd caches" >&2
        exit 1
      fi
    elif [ -e "$qmd_link" ]; then
      echo "lumi: $qmd_link exists and is not a directory or symlink" >&2
      exit 1
    fi
    run chmod 700 "$qmd_target"
    if [ ! -e "$qmd_link" ]; then
      run ln -s "$qmd_target" "$qmd_link"
    fi
  '';

  # No lumi-specific Telegram bot exists in the secrets plane. Reuse the
  # otherwise unused Morrow bot for the first incarnation; rotate this secret name
  # when a purpose-built @lumi bot is created.
  sops.secrets."ai-services-shared-env" = {};
  sops.secrets."lumi-paste-token" = {};
  sops.secrets."morrow-telegram" = {};
  sops.templates."zeroclaw-lumi.env" = {
    mode = "0400";
    content = ''
      ${config.sops.placeholder."ai-services-shared-env"}
      ZEROCLAW_TELEGRAM_BOT_TOKEN=${config.sops.placeholder."morrow-telegram"}
    '';
  };

  programs.zeroclaw-user = {
    enable = true;
    envFile = toString config.sops.templates."zeroclaw-lumi.env".path;
    telegramAllowedUsers = [
      "8679391100"
      "8207284912"
    ];
  };

  programs.firecrawl-local = {
    enable = true;
    port = 3002;
    cloud = "off";
    browser = "never";
    memoryMax = "128M";
  };

  home.file.".local/bin/devin".source = pkgs.writeShellScript "devin" ''
    exe="$HOME/.local/share/devin/cli/_versions/current/bin/devin"
    if [ ! -x "$exe" ]; then
      echo "devin: install missing at $exe" >&2
      exit 1
    fi
    export DEVIN_PERMISSION_MODE="''${DEVIN_PERMISSION_MODE:-smart}"
    exec "$exe" "$@"
  '';

  home.file.".local/bin/lumi-agent".source = pkgs.writeShellScript "lumi-agent" ''
    tmux=${pkgs.tmux}/bin/tmux
    session=agent-lumi

    pane_is_devin() {
      [ "$1" = "devin" ] && return 0
      [ -n "$2" ] && pgrep -x -P "$2" devin >/dev/null 2>&1
    }

    target=$session
    if ! "$tmux" has-session -t "$session" 2>/dev/null; then
      existing_session=
      while read -r pane_session pane_pid pane_cmd; do
        if pane_is_devin "$pane_cmd" "$pane_pid"; then
          existing_session=$pane_session
          break
        fi
      done < <("$tmux" list-panes -a -F '#{session_name} #{pane_pid} #{pane_current_command}' 2>/dev/null)
      if [ -n "$existing_session" ]; then
        target=$existing_session
      fi
    fi

    devin_pane=
    if ! "$tmux" has-session -t "$target" 2>/dev/null; then
      devin_pane=$("$tmux" new-session -d -P -F '#{pane_id}' -s "$session" -n agent -c "$HOME" "$HOME/.local/bin/devin")
      target=$session
    fi

    devin_count=0
    shell_count=0
    while read -r pane_id pane_cmd pane_pid; do
      if pane_is_devin "$pane_cmd" "$pane_pid"; then
        devin_count=$((devin_count + 1))
        if [ -z "$devin_pane" ]; then
          devin_pane=$pane_id
        fi
      else
        shell_count=$((shell_count + 1))
      fi
    done < <("$tmux" list-panes -s -t "$target" -F '#{pane_id} #{pane_current_command} #{pane_pid}' 2>/dev/null)

    if [ "$devin_count" -eq 0 ] && [ -z "$devin_pane" ]; then
      devin_pane=$("$tmux" new-window -d -P -F '#{pane_id}' -t "$target" -n agent -c "$HOME" "$HOME/.local/bin/devin")
    fi

    if [ "$shell_count" -eq 0 ] && [ -n "$devin_pane" ]; then
      "$tmux" split-window -h -t "$devin_pane" -c "$HOME"
      "$tmux" select-pane -t "$devin_pane"
    fi

    if [ -n "''${TMUX:-}" ]; then
      current_session=$("$tmux" display-message -p '#S')
      if [ "$current_session" != "$target" ]; then
        exec "$tmux" switch-client -t "$target"
      fi
      echo "lumi-agent: already in tmux session $target"
    elif [ -t 0 ] && [ -t 1 ]; then
      exec "$tmux" attach-session -t "$target"
    else
      echo "lumi-agent: tmux session $target is ready; attach with: tmux attach -t $target"
    fi
  '';

  home.file."public/lumi/index.html".text = ''
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="description" content="lumi edge node">
      <title>lumi · edge node</title>
      <style>
        :root { color-scheme: dark; font-family: Inter, ui-sans-serif, system-ui, sans-serif; }
        body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #08111f; color: #e6edf7; }
        main { width: min(42rem, calc(100vw - 2rem)); padding: 3rem; border: 1px solid #29415f; border-radius: 1.25rem; background: linear-gradient(145deg, #101d31, #0a1424); box-shadow: 0 1.5rem 4rem #0008; }
        h1 { margin: 0 0 .5rem; font-size: clamp(2.5rem, 8vw, 4.5rem); letter-spacing: -.06em; }
        p { color: #9fb2cc; line-height: 1.65; }
        .status { display: inline-flex; gap: .5rem; align-items: center; margin: .5rem 0 1.5rem; padding: .45rem .75rem; border-radius: 999px; background: #0d2b1d; color: #7ee2a8; font-weight: 650; }
        .status::before { content: ""; width: .55rem; height: .55rem; border-radius: 50%; background: #37d67a; box-shadow: 0 0 1rem #37d67a; }
        nav { display: flex; flex-wrap: wrap; gap: .75rem; margin-top: 1.5rem; }
        a { color: #9ecbff; text-decoration: none; padding: .65rem .9rem; border: 1px solid #29415f; border-radius: .7rem; background: #ffffff08; }
        a:hover { border-color: #5f85b7; background: #ffffff12; }
      </style>
    </head>
    <body>
      <main>
        <h1>lumi</h1>
        <div class="status">edge online</div>
        <p>Production ingress for lightweight fleet services, served through Cloudflare Tunnel and Traefik on a small Debian VPS.</p>
        <nav aria-label="Links">
          <a href="https://bountystash.com/">Bountystash</a>
          <a href="https://matt.bountystash.com/">Matt Ji</a>
          <a href="https://github.com/shaoyanji">GitHub</a>
        </nav>
      </main>
    </body>
    </html>
  '';

  xdg.configFile."traefik/traefik.yml".text = ''
    global:
      checkNewVersion: false
      sendAnonymousUsage: false
    log:
      level: WARN
    entryPoints:
      web:
        address: "127.0.0.1:8080"
    api:
      dashboard: false
    providers:
      file:
        filename: "${config.xdg.configHome}/traefik/dynamic.yml"
        watch: true
  '';

  xdg.configFile."traefik/dynamic.yml".text = ''
    http:
      routers:
        lumi-site:
          rule: "Host(`lumi.bountystash.com`)"
          entryPoints:
            - web
          middlewares:
            - security-headers
          service: lumi-site
        lumi-paste:
          rule: "Host(`lumi.bountystash.com`) && PathPrefix(`/v1`)"
          entryPoints:
            - web
          middlewares:
            - security-headers
          service: lumi-paste
      middlewares:
        security-headers:
          headers:
            frameDeny: true
            contentTypeNosniff: true
            referrerPolicy: "strict-origin-when-cross-origin"
      services:
        lumi-site:
          loadBalancer:
            servers:
              - url: "http://127.0.0.1:8081"
        lumi-paste:
          loadBalancer:
            servers:
              - url: "http://127.0.0.1:8082"
  '';

  services.fleetSentinelPush = {
    enable = true;
    generationMaxAgeHours = 30.0;
    watchUserUnits = [
      "lumi-home-manager-update.service"
      "lumi-home-manager-gc.service"
      "lumi-vault-sync.service"
      "lumi-memory-sync.service"
      "lumi-maintenance-report.service"
    ];
  };

  systemd.user.services.traefik = {
    Unit = {
      Description = "Traefik edge proxy for lumi.bountystash.com";
      Wants = ["lumi-web.service"];
      After = ["lumi-web.service"];
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    Service = {
      ExecStart = "${pkgs.traefik}/bin/traefik --configFile=${config.xdg.configHome}/traefik/traefik.yml";
      Restart = "always";
      RestartSec = 3;
      Environment = [
        "GOMEMLIMIT=64MiB"
        "GOGC=50"
      ];
      MemoryMax = "96M";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = ["default.target"];
  };

  systemd.user.services.lumi-web = {
    Unit = {
      Description = "lumi static site backend";
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    Service = {
      ExecStart = "${pkgs.darkhttpd}/bin/darkhttpd ${config.home.homeDirectory}/public/lumi --addr 127.0.0.1 --port 8081 --no-listing";
      Restart = "always";
      RestartSec = 2;
      MemoryMax = "32M";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = ["default.target"];
  };

  systemd.user.services.lumi-paste = {
    Unit = {
      Description = "lumi-paste — authenticated paste drop behind lumi.bountystash.com/v1";
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    Service = {
      ExecStart = "${pkgs.python3}/bin/python3 ${../modules/user/lumi-paste/server.py}";
      Environment = [
        "PASTE_TOKEN_FILE=${config.sops.secrets."lumi-paste-token".path}"
        "PASTE_SPEC=${../modules/user/lumi-paste/openapi.yaml}"
        "PASTE_DB=${config.xdg.stateHome}/lumi-paste/pastes.sqlite"
      ];
      Restart = "always";
      RestartSec = 2;
      MemoryMax = "48M";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = ["default.target"];
  };

  systemd.user.services.fetch-us-proxy = {
    Unit = {
      Description = "Tailnet-bound forward proxy for the US fetch lane";
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    Service = {
      ExecStart = "${pkgs.writeShellScript "fetch-us-proxy" ''
                set -eu
                ip=""
                for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
                  ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | head -n 1 || true)"
                  case "$ip" in
                    100.*) break ;;
                    *) ip=""; sleep 1 ;;
                  esac
                done
                if [ -z "$ip" ]; then
                  echo "fetch-us-proxy: no tailnet IPv4 address" >&2
                  exit 1
                fi
                conf="''${XDG_RUNTIME_DIR:-/tmp}/fetch-us-proxy-tinyproxy.conf"
        {
          printf 'Port 8470\n'
          printf 'Listen %s\n' "$ip"
          printf 'Timeout 60\n'
          printf 'LogLevel Error\n'
          printf 'MaxClients 4\n'
          printf 'DisableViaHeader Yes\n'
          printf 'Allow 100.64.0.0/10\n'
          printf 'ConnectPort 443\n'
        } >"$conf"
        exec ${pkgs.tinyproxy}/bin/tinyproxy -d -c "$conf"
      ''}";
      Restart = "always";
      RestartSec = 3;
      MemoryMax = "48M";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
    Install.WantedBy = ["default.target"];
  };

  # Bounded control plane for the resident agent. The switch service is manual;
  # the update timer is the requested daily origin/Home Manager lane. ZeroClaw
  # may start these exact units through systemctl, but cannot mutate the unit
  # definitions or expand their command surface.
  # qmd opens its SQLite index in WAL mode even for search, so a read-only
  # ~/.cache makes the agent's nominally read-only query fail before BM25 runs.
  # Keep the vault itself read-only to ZeroClaw, but add the one index directory
  # the qmd implementation must write beside the module's data/repo paths.
  systemd.user.services.zeroclaw.Service.ReadWritePaths = lib.mkForce (
    lib.concatStringsSep " " [
      config.programs.zeroclaw-user.dataDir
      "${config.xdg.cacheHome}/qmd"
    ]
  );
  systemd.user.services.agent-tmux.Service.ReadWritePaths = lib.mkForce (
    lib.concatStringsSep " " [
      config.programs.zeroclaw-user.dataDir
      "${config.xdg.cacheHome}/qmd"
    ]
  );

  systemd.user.services.lumi-vault-sync = {
    Unit = {
      Description = "Sync the canonical Obsidian vault";
      Wants = ["sops-nix.service"];
      After = ["sops-nix.service"];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control vault-sync";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "10min";
      Restart = "on-failure";
      RestartSec = "2min";
      MemoryMax = "192M";
      CPUQuota = "50%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.services.lumi-memory-sync = {
    Unit = {
      Description = "Refresh lumi's shared qmd memory index after vault sync";
      Wants = ["sops-nix.service"];
      Requires = ["lumi-vault-sync.service"];
      After = [
        "sops-nix.service"
        "lumi-vault-sync.service"
      ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control qmd-index";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "15min";
      Restart = "on-failure";
      RestartSec = "2min";
      MemoryMax = "256M";
      CPUQuota = "50%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment =
        maintenanceLaneEnvironment
        ++ [
          "XDG_CACHE_HOME=${config.xdg.cacheHome}"
          "XDG_CONFIG_HOME=${config.xdg.configHome}"
        ];
    };
  };

  systemd.user.timers.lumi-memory-sync = {
    Unit.Description = "Daily Obsidian vault sync and qmd refresh";
    Timer = {
      # Outside the fleet's 03:00-05:30 live-host quiet window.
      OnCalendar = "*-*-* 02:40:00";
      RandomizedDelaySec = "10min";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };

  systemd.user.services.lumi-zettel-stage = {
    Unit = {
      Description = "Validate and stage one ZeroClaw zettel packet as a reviewed patch";
      Wants = ["sops-nix.service"];
      After = ["sops-nix.service"];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${zettelStageRun}/bin/lumi-zettel-stage-run";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "15min";
      MemoryMax = "384M";
      CPUQuota = "50%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateUsers = true;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      ReadWritePaths = lib.concatStringsSep " " [
        "${config.home.homeDirectory}/vaults/personal"
        "${config.programs.zeroclaw-user.workspace}/zettel-spool"
      ];
      UMask = "0077";
      Environment =
        maintenanceLaneEnvironment
        ++ [
          "ZETTEL_VAULT=${config.home.homeDirectory}/vaults/personal"
          "ZETTEL_WORKSPACE=${config.programs.zeroclaw-user.workspace}"
        ];
    };
  };

  systemd.user.services.lumi-zettel-publish = {
    Unit = {
      Description = "Publish exactly one reviewed ZeroClaw zettel patch to the canonical vault";
      Wants = ["sops-nix.service"];
      After = ["sops-nix.service"];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${zettelPublishRun}/bin/lumi-zettel-publish-run";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "10min";
      MemoryMax = "384M";
      CPUQuota = "50%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateUsers = true;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      ReadWritePaths = lib.concatStringsSep " " [
        "${config.home.homeDirectory}/vaults/personal"
        "${config.programs.zeroclaw-user.workspace}/zettel-spool"
      ];
      UMask = "0077";
      Environment =
        maintenanceLaneEnvironment
        ++ [
          "ZETTEL_VAULT=${config.home.homeDirectory}/vaults/personal"
          "ZETTEL_WORKSPACE=${config.programs.zeroclaw-user.workspace}"
        ];
    };
  };

  systemd.user.services.lumi-home-manager-switch = {
    Unit = {
      Description = "Bounded clanker-backed Home Manager activation for lumi";
      Wants = ["sops-nix.service"];
      After = ["sops-nix.service"];
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control hm-switch";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "90min";
      MemoryMax = "384M";
      CPUQuota = "75%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.services.lumi-home-manager-update = {
    Unit = {
      Description = "Daily origin fast-forward and clanker-backed Home Manager activation for lumi";
      Wants = ["sops-nix.service"];
      After = ["sops-nix.service"];
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control hm-update";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "90min";
      MemoryMax = "384M";
      CPUQuota = "75%";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.timers.lumi-home-manager-update = {
    Unit.Description = "Daily Home Manager update from origin";
    Timer = {
      # Outside the fleet's 03:00-05:30 live-host quiet window, and clear of
      # the vault/qmd lane so the 961 MiB host runs at most one maintenance job.
      OnCalendar = "*-*-* 05:45:00";
      RandomizedDelaySec = "10min";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };

  systemd.user.services.lumi-home-manager-gc = {
    Unit.Description = "Bounded user generation expiry and Nix store cleanup for lumi";
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control hm-gc";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "30min";
      MemoryMax = "256M";
      CPUQuota = "50%";
      Nice = 19;
      IOSchedulingClass = "idle";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.timers.lumi-home-manager-gc = {
    Unit.Description = "Daily user generation expiry and Nix store cleanup";
    Timer = {
      OnCalendar = "*-*-* 01:35:00";
      RandomizedDelaySec = "10min";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };

  # Debian security updates already belong to unattended-upgrades. This is the
  # manual operator lane for a full apt maintenance pass. It is systemd-owned so
  # the task surface does not need to run `lumi-control debian-update` directly;
  # NoNewPrivileges is deliberately absent because sudo is the privilege boundary
  # into apt.
  systemd.user.services.lumi-debian-update = {
    Unit.Description = "Bounded Debian package maintenance for lumi";
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control debian-update";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "45min";
      MemoryMax = "256M";
      CPUQuota = "50%";
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.services.lumi-maintenance-report = {
    Unit.Description = "Daily lumi Debian and agent maintenance report";
    Service = {
      Type = "oneshot";
      ExecStart = "${lumiControl}/bin/lumi-control maintenance-report";
      WorkingDirectory = config.home.homeDirectory;
      TimeoutStartSec = "5min";
      MemoryMax = "128M";
      NoNewPrivileges = true;
      PrivateTmp = true;
      Environment = maintenanceLaneEnvironment;
    };
  };

  systemd.user.timers.lumi-maintenance-report = {
    Unit.Description = "Daily lumi maintenance report";
    Timer = {
      OnCalendar = "*-*-* 06:10:00";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };
}

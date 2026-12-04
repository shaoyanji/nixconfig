# Infrastructure monitoring + backups for frieren.
# Whys, retirements and traps: note frieren-ops-history; runbook .agents/deploy/hosts/frieren.md.
{
  self,
  pkgs,
  config,
  lib,
  systemdJobs,
  user,
  ...
}: let
  qmdEisenEmbedSync = import ../../modules/scripts/qmd-eisen-embed-sync.nix {inherit pkgs;};

  resticBackup = config.services.restic.backups.frieren-local;

  # Structure check plus a sampled restore, so a broken repository cannot pass silently.
  resticDrill = pkgs.writeShellScript "restic-drill" ''
    set -euo pipefail
    export RESTIC_REPOSITORY=${lib.escapeShellArg (toString resticBackup.repository)}
    export RESTIC_PASSWORD_FILE=${lib.escapeShellArg (toString resticBackup.passwordFile)}
    export HOME=/root
    export XDG_CACHE_HOME=/tmp/restic-drill-cache
    restic=${pkgs.restic}/bin/restic

    echo "== restic check (repository integrity) =="
    "$restic" check

    echo "== sampled restore (latest snapshot: /srv/private/home-assistant) =="
    latest=$("$restic" snapshots latest --json | ${pkgs.jq}/bin/jq -r '.[0].short_id')
    scratch=$(${pkgs.coreutils}/bin/mktemp -d /srv/backup/.restic-drill.XXXXXX)
    trap '${pkgs.coreutils}/bin/rm -rf "$scratch"' EXIT
    "$restic" restore "$latest" --target "$scratch" --include /srv/private/home-assistant
    # Assert real restored content: configuration.yaml is an absolute symlink into /etc, so `test -f` would resolve the LIVE file and prove nothing.
    test -d "$scratch/srv/private/home-assistant"
    test -n "$(${pkgs.findutils}/bin/find "$scratch/srv/private/home-assistant" -type f -print -quit)"
    echo "restic drill OK: restored a sample from snapshot $latest"
  '';

  # The same drill for the lumi offsite lane, against its own repository on
  # BurgerNAS. Until the sudoers pin on lumi lands no snapshot can exist, and
  # that state is a report, not a red: the drill proves itself the hour the
  # first snapshot lands, and a missing-pin report beats a silent failure.
  resticDrillLumi = pkgs.writeShellScript "restic-drill-lumi" ''
    set -euo pipefail
    export RESTIC_REPOSITORY="sftp:devji@192.168.3.92:/volume1/backup/lumi/restic"
    export RESTIC_PASSWORD_FILE=${lib.escapeShellArg (toString config.services.restic.backups.lumi-offsite.passwordFile)}
    export HOME=/root
    export XDG_CACHE_HOME=/tmp/restic-drill-lumi-cache
    restic="${pkgs.restic}/bin/restic"
    sftpopt="-o sftp.command=${burgernasSftp}"

    echo "== lumi-offsite repository check =="
    "$restic" $sftpopt check

    count=$("$restic" $sftpopt snapshots --json | ${pkgs.jq}/bin/jq 'length')
    if [ "$count" -eq 0 ]; then
      echo "lumi drill REPORT: repository healthy but zero snapshots — the sudoers pin on lumi is the open preflight (note lumi-no-backup-open-2026-12-02)"
      exit 0
    fi

    echo "== sampled restore (latest snapshot: home/devji/.config) =="
    latest=$("$restic" $sftpopt snapshots latest --json | ${pkgs.jq}/bin/jq -r '.[0].short_id')
    scratch=$(${pkgs.coreutils}/bin/mktemp -d /srv/backup/.restic-drill-lumi.XXXXXX)
    trap '${pkgs.coreutils}/bin/rm -rf "$scratch"' EXIT
    "$restic" $sftpopt restore "$latest" --target "$scratch" --include /run/lumi-pull/home/devji/.config
    test -n "$(${pkgs.findutils}/bin/find "$scratch" -type f -print -quit)"
    echo "lumi drill OK: restored a sample from snapshot $latest"
  '';

  # Ledger projection; see scripts/task/turns-fuse.sh. Runs as the checkout owner (flake eval as root fails on libgit2 ownership), dropping to postgres for psql only.
  turnsFuse = pkgs.writeShellScript "turns-fuse" ''
    set -euo pipefail
    cd ${lib.escapeShellArg "${user.home}/Documents/nixconfig"}
    ${pkgs.git}/bin/git pull --ff-only --quiet || echo "turns-fuse: pull skipped, loading the checkout as it stands"
    notes=$(${pkgs.coreutils}/bin/mktemp)
    trap '${pkgs.coreutils}/bin/rm -f "$notes"' EXIT
    ${config.nix.package}/bin/nix eval --json .#agentsNotes.index >"$notes"
    NOTES="$notes" ${pkgs.bash}/bin/bash scripts/task/turns-fuse.sh --sql |
      ${config.security.wrapperDir}/sudo -n -u postgres ${config.services.postgresql.package}/bin/psql -q -v ON_ERROR_STOP=1 -d fleet
    for t in turn turn_claim turn_file note; do
      printf '%s %s\n' "$t" "$(${config.security.wrapperDir}/sudo -n -u postgres ${config.services.postgresql.package}/bin/psql -d fleet -Atc "select count(*) from $t")"
    done
  '';

  burgernasSftp = pkgs.writeShellScript "burgernas-sftp" ''
    exec ${pkgs.openssh}/bin/ssh -i /root/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new devji@192.168.3.92 /usr/local/bin/sftp-server "$@"
  '';

  fleetGatusReport =
    pkgs.writers.writePython3Bin "fleet-gatus-report" {
      libraries = [pkgs.python3Packages.websockets];
      flakeIgnore = ["E501" "E302" "E305" "E203" "W503"];
    } ''
      import asyncio
      import json
      import sys
      import urllib.request
      import uuid
      import websockets

      # delphi's gatus answers here since frieren's own was retired 2026-11-04 (Story: note frieren-ops-history); loopback now has no monitor UI behind it.
      endpoint = "http://100.123.145.53:8181/api/v1/endpoints/statuses"
      try:
          req = urllib.request.Request(endpoint, headers={"User-Agent": "FleetGatusReporter/1.0"})
          with urllib.request.urlopen(req, timeout=5) as resp:
              data = json.loads(resp.read().decode())
      except Exception as e:
          msg = "⚠️ [Fleet Monitoring Alert - 05:00 AM] Gatus API unreachable at %s: %s\nGatus: delphi (100.123.145.53)" % (endpoint, str(e))
          print("FAILED: 1")
          print(msg)
          sys.exit(1)

      total = len(data)
      failed = [d for d in data if not d.get("results", [{}])[-1].get("success", False)]
      # A sentinel check asserts on the state this audit repairs, so a degraded sentinel marks
      # itself DOWN and retriggers the cascade that just failed: the audit records `fallback`, the
      # sentinel stays degraded, and the loop renews every morning (measured 2026-12-01). The
      # scorecard still lists those checks; only the trigger below skips them.
      trigger = [d for d in failed if "sentinel" not in (d.get("name") or "").lower()]
      if failed:
          header = "🚨 [Fleet Monitoring ALERT - 05:00 AM] %d of %d services DEGRADED." % (len(failed), total)
      else:
          header = "📊 [Fleet Monitoring Scorecard - 05:00 AM] All %d services NOMINAL." % total

      lines = [header, "Gatus: delphi (100.123.145.53)"]
      for d in data:
          name = d.get("name")
          group = d.get("group", "fleet")
          res = d.get("results", [{}])[-1]
          status = "UP" if res.get("success") else "DOWN"
          dur_ms = round(res.get("duration", 0) / 1000000.0, 1)
          lines.append("• %s (%s): %s (%.1f ms)" % (name, group, status, dur_ms))

      report = "\n".join(lines)
      print("FAILED: %d" % len(failed))
      print(report)

      async def send_to_simplex():
          corr_id = str(uuid.uuid4())[:8]
          rpc_req = {"corrId": corr_id, "cmd": "#Fleet " + report}
          async with websockets.connect("ws://127.0.0.1:5225") as ws:
              await ws.send(json.dumps(rpc_req))
              await asyncio.wait_for(ws.recv(), timeout=5.0)

      try:
          asyncio.run(send_to_simplex())
          print("Report dispatched to SimpleX #Fleet.")
      except Exception as e:
          sys.stderr.write("WARN: Failed to deliver 5AM report to SimpleX #Fleet: %s\n" % str(e))

      if trigger:
          sys.exit(1)
    '';

  makeAudibleBatchLiberation = {
    name,
    timeoutSecs,
    limitBooks ? null,
    limitGb ? null,
    windowDesc,
    nice ? 10,
    ionice ? null,
  }: let
    limitArg =
      if limitGb != null
      then "--limit-gb ${toString limitGb}"
      else if limitBooks != null
      then "--limit-books ${toString limitBooks}"
      else "--limit-books 50";
    priorityPrefix =
      if nice != null && ionice != null
      then "${pkgs.coreutils}/bin/nice -n ${toString nice} ${pkgs.util-linux}/bin/ionice -c ${toString ionice}"
      else if nice != null
      then "${pkgs.coreutils}/bin/nice -n ${toString nice}"
      else "";
    pythonWithWebsockets = pkgs.python3.withPackages (ps: [ps.websockets]);
  in
    pkgs.writeShellScript name ''
            set -euo pipefail

            echo "=== [$(date)] Starting Scheduled Phased Audible Liberation (${windowDesc}) ==="

            # 1. Storage safety guard (require at least 250 GB available on /srv/data)
            AVAIL_GB=$(${pkgs.coreutils}/bin/df -BG /srv/data | ${pkgs.gawk}/bin/awk "NR==2 {gsub(/G/,\"\"); print \$4}")
            echo "Available storage on /srv/data: ''${AVAIL_GB} GB"

            MIN_HEADROOM_GB=250
            if [ "$AVAIL_GB" -lt "$MIN_HEADROOM_GB" ]; then
              MSG="⚠️ [Audible Liberation Skipped] Storage headroom too low (''${AVAIL_GB} GB free < ''${MIN_HEADROOM_GB} GB threshold). Pausing liberation."
              echo "$MSG" >&2
              SIMPLEX_RPC="${../../modules/user/ai/skills/simplex-admin/scripts/simplex-rpc.py}"
              if [ ! -f "$SIMPLEX_RPC" ]; then
                SIMPLEX_RPC="${user.home}/.gemini/config/skills/simplex-admin/scripts/simplex-rpc.py"
              fi
              if [ -f "$SIMPLEX_RPC" ]; then
                ${pythonWithWebsockets}/bin/python3 "$SIMPLEX_RPC" --send-group "#Fleet" "$MSG" || true
              fi
              exit 0
            fi

            # 2. Hard timeout enforcement:
            TIMEOUT_SECS=${toString timeoutSecs}
            LIBATION_BIN="${pkgs.libation}/bin/libationcli"

            echo "Executing: $LIBATION_BIN liberate ${limitArg}"
            BATCH_START_TIME=$(${pkgs.coreutils}/bin/date +%s)
            PRE_COUNT=$(${pkgs.findutils}/bin/find /srv/data/audiobooks/Books -type f -name "*.m4b" | ${pkgs.coreutils}/bin/wc -l || echo 0)

            ${priorityPrefix} \
              ${pkgs.coreutils}/bin/timeout --preserve-status -s TERM "$TIMEOUT_SECS" \
              "$LIBATION_BIN" liberate ${limitArg} || {
              EXIT_CODE=$?
              if [ "$EXIT_CODE" -eq 124 ] || [ "$EXIT_CODE" -eq 143 ]; then
                echo "=== [$(date)] Hit window cutoff timer (${windowDesc}); stopped gracefully ==="
              else
                echo "=== [$(date)] libationcli exited with code $EXIT_CODE ==="
              fi
            }

            BATCH_END_TIME=$(${pkgs.coreutils}/bin/date +%s)
            DURATION_MINS=$(( (BATCH_END_TIME - BATCH_START_TIME) / 60 ))
            POST_COUNT=$(${pkgs.findutils}/bin/find /srv/data/audiobooks/Books -type f -name "*.m4b" | ${pkgs.coreutils}/bin/wc -l || echo 0)
            NEW_BOOKS=$(( POST_COUNT - PRE_COUNT ))
            NEW_AVAIL_GB=$(${pkgs.coreutils}/bin/df -BG /srv/data | ${pkgs.gawk}/bin/awk "NR==2 {gsub(/G/,\"\"); print \$4}")

            REPORT="📚 [Audible Batch Liberation - ${windowDesc}]
      Batch Duration: ''${DURATION_MINS}m
      New Books Converted: ''${NEW_BOOKS}
      Total Library Size: ''${POST_COUNT} books
      Remaining Free Space: ''${NEW_AVAIL_GB} GB"

            echo "$REPORT"

            # 3. Post-batch Audiobookshelf notification / library check
            if ${pkgs.curl}/bin/curl -s -f http://127.0.0.1:13378/healthcheck >/dev/null 2>&1; then
              echo "Audiobookshelf is healthy on port 13378."
            fi

            # 4. Dispatch status report to SimpleX #Fleet
            SIMPLEX_RPC="${../../modules/user/ai/skills/simplex-admin/scripts/simplex-rpc.py}"
            if [ ! -f "$SIMPLEX_RPC" ]; then
              SIMPLEX_RPC="${user.home}/.gemini/config/skills/simplex-admin/scripts/simplex-rpc.py"
            fi
            if [ -f "$SIMPLEX_RPC" ]; then
              ${pythonWithWebsockets}/bin/python3 "$SIMPLEX_RPC" --send-group "#Fleet" "$REPORT" || true
            fi

            echo "=== [$(date)] Phased Audible Liberation Batch Finished Successfully ==="
    '';

  agentCascadeScript = ''
    run_agent_cascade() {
      local prompt="$1" hermes_env

      # Tier 1 is the OAuth account route: a nightly audit is many requests and the key's free
      # tier is ~20/day, so one 429 there ended the job. Fallback tiers read keys from these files —
      # agy reads GEMINI_API_KEY only under modelProvider=gemini, which this no longer sets.
      # Rendered LAST, so the sops-owned file wins over ~/.hermes/.env.
      for hermes_env in "${user.home}/.hermes/.env" "${user.home}/.config/hermes/hermes.env"; do
        if [ -f "$hermes_env" ]; then
          set -a
          # shellcheck disable=SC1090
          source "$hermes_env" 2>/dev/null || true
          set +a
        fi
      done

      echo "=== [$(date)] Agent Cascade: Attempting Tier 1 (agy / gemini-4-hydrogen-high) ==="
      if ${pkgs.antigravity-cli}/bin/agy --model "''${GEMINI_MODEL:-gemini-4-hydrogen-high}" --output-format json --dangerously-skip-permissions -p "$prompt"; then
        echo "=== [$(date)] Agent Cascade: Tier 1 (agy) succeeded. ==="
        return 0
      fi
      echo "=== [$(date)] WARN: agy failed (credit exhaustion, quota, or execution error). Attempting fallback... ===" >&2

      # Tier 2: Freebuff Headless (autonomous multi-session broker)
      if command -v freebuff-headless >/dev/null 2>&1 || [ -x "${user.home}/.local/bin/freebuff-headless" ]; then
        echo "=== [$(date)] Agent Cascade: Attempting Tier 2 (freebuff-headless) ==="
        local fb_bin
        fb_bin="$(command -v freebuff-headless 2>/dev/null || echo "${user.home}/.local/bin/freebuff-headless")"
        if "$fb_bin" -C ${user.home} -t 600 "$prompt"; then
          echo "=== [$(date)] Agent Cascade: Tier 2 (freebuff-headless) succeeded. ==="
          return 0
        fi
        echo "=== [$(date)] WARN: freebuff-headless failed. Attempting Tier 3 fallback... ===" >&2
      fi

      # Tier 3 is `hermes chat -q … --oneshot -Q`, not top-level `hermes -q` — .agents/deploy/hosts/frieren.md §"Agent scheduler".
      if command -v hermes >/dev/null 2>&1 || [ -x "/run/current-system/sw/bin/hermes" ]; then
        echo "=== [$(date)] Agent Cascade: Attempting Tier 3 (hermes) ==="
        local hermes_bin
        hermes_bin="$(command -v hermes 2>/dev/null || echo "/run/current-system/sw/bin/hermes")"

        if "$hermes_bin" chat -q "$prompt" --oneshot -Q --run-budget 600; then
          echo "=== [$(date)] Agent Cascade: Tier 3 (hermes) succeeded. ==="
          return 0
        fi
        echo "=== [$(date)] WARN: hermes failed. ===" >&2
      fi

      # Tier 4 was Crush. Retired 2026-11-06: free credits exhausted, so a call there burned a turn
      # and failed. Three tiers is the cascade — do not add Crush back without a paid quota (see `.agents/skills/crush`).
      echo "=== [$(date)] ERROR: All agent execution tiers in cascade failed. ===" >&2
      return 1
    }
  '';

  agySystemRunner = pkgs.writeShellScript "agy-system-runner" ''
    set -euo pipefail

    SYSTEM_FILE="${user.home}/SYSTEM.md"

    if [ ! -f "$SYSTEM_FILE" ]; then
      echo "No SYSTEM.md found in ${user.home}. Skipping execution."
      exit 0
    fi

    # The outcome of an audit is state, not prose: the unit writes its record to /var/lib/agy-system
    # (not $HOME — the sentinel runs ProtectHome), and SYSTEM.md keeps its one human/agent owner —
    # .agents/deploy/hosts/frieren.md §"Agent scheduler".
    STATE_DIR="''${AGY_STATE_DIR:-/var/lib/agy-system}"
    if ! mkdir -p "$STATE_DIR" 2>/dev/null; then
      echo "=== [$(date)] WARN: cannot create $STATE_DIR; recording to the journal only ===" >&2
      STATE_DIR=""
    fi
    record_outcome() {
      local outcome="$1" reason="$2"
      echo "=== [$(date)] Audit outcome: $outcome ($reason) ==="
      if [ -n "$STATE_DIR" ]; then
        printf '%s\t%s\t%s\n' "$(date -Iseconds)" "$outcome" "$reason" > "$STATE_DIR/last-run"
      fi
    }

    # A Persistent timer fires seconds into boot, so the audit waits for the host to settle — .agents/deploy/hosts/frieren.md §"Agent scheduler".
    SETTLE_SECS=''${AGY_BOOT_SETTLE_SECS:-600}
    UPTIME_FILE=''${AGY_UPTIME_FILE:-/proc/uptime}
    UPTIME_SECS=$(cut -d. -f1 "$UPTIME_FILE")
    if [ "$UPTIME_SECS" -lt "$SETTLE_SECS" ]; then
      WAIT_SECS=$((SETTLE_SECS - UPTIME_SECS))
      echo "=== [$(date)] Boot catch-up at ''${UPTIME_SECS}s uptime; waiting ''${WAIT_SECS}s for services to settle before auditing ==="
      sleep "$WAIT_SECS"
    fi

    echo "=== [$(date)] Found $SYSTEM_FILE. Preparing execution... ==="
    ARCHIVE_DIR="${user.home}/.agents/system"
    mkdir -p "$ARCHIVE_DIR"
    ARCHIVE_COPY="$ARCHIVE_DIR/SYSTEM-$(date +%Y%m%d_%H%M%S).md"
    cp "$SYSTEM_FILE" "$ARCHIVE_COPY"

    cd ${user.home}

    # --- STEP 1: Deterministic Health & Self-Repair (Runs 100% locally with 0 API tokens) ---
    echo "=== [$(date)] Step 1: Performing deterministic service checks ==="
    FAILED_SYS=$( (systemctl --failed --no-pager --plain --quiet | grep -v "0 loaded" || true) | wc -l)
    FAILED_USER=$( (systemctl --user --failed --no-pager --plain --quiet | grep -v "0 loaded" || true) | wc -l)

    # Read backup and upgrade failures BEFORE reset-failed. A reset sets the unit's Result back to
    # success, so a count taken afterwards reads 0 and the quiet path calls a lost backup clean —
    # measured 2026-11-26: burgernas died 04:20 exit 130 and the same audit reported "backups clean".
    BACKUP_FAILS=$( (systemctl is-failed postgresqlBackup-immich.service restic-backups-frieren-local.service restic-backups-frieren-burgernas.service 2>/dev/null | grep failed || true) | wc -l)
    UPGRADE_FAILED=0
    if systemctl is-failed nixos-upgrade.service >/dev/null 2>&1; then
      UPGRADE_FAILED=1
    fi

    if [ "$FAILED_SYS" -gt 0 ]; then
      echo "Detected failed system units. Attempting reset-failed..."
      systemctl reset-failed || true
    fi
    if [ "$FAILED_USER" -gt 0 ]; then
      echo "Detected failed user units. Attempting reset-failed..."
      systemctl --user reset-failed || true
    fi

    BTRFS_ERRS=$(btrfs device stats / 2>/dev/null | awk '{s+=$2} END {print s}' || echo 0)

    # --- STEP 1b: Gatus Fleet Monitoring & 5:00 AM SimpleX Dispatch ---
    echo "=== [$(date)] Step 1b: Running Gatus 5:00 AM fleet scorecard & SimpleX dispatch ==="
    GATUS_DOWN=0
    if ! ${fleetGatusReport}/bin/fleet-gatus-report; then
      echo "=== [$(date)] Gatus fleet monitor reported service failure(s) ==="
      GATUS_DOWN=1
    fi

    # --- STEP 2: System One Decision Triage (Julia-1 & Laya) ---
    echo "=== [$(date)] Step 2: Running System One Decision Triage (Julia-1) ==="
    # TOON on disk, one decode, structural count. A grep here reported 0 on any reformatting, which reads as "no TIER 1 repairs" and decides nothing.
    TRIAGE_TOON="/tmp/systemone-system-triage.toon"
    TIER1_COUNT=0
    if command -v systemone-decision >/dev/null 2>&1; then
      systemone-decision --model julia-1 triage-system "$SYSTEM_FILE" 2>/dev/null \
        | ${pkgs.llm-agents.toon}/bin/toon -e > "$TRIAGE_TOON" 2>/dev/null || true
      if [ -s "$TRIAGE_TOON" ]; then
        TIER1_COUNT=$(${pkgs.llm-agents.toon}/bin/toon -d < "$TRIAGE_TOON" 2>/dev/null \
          | ${pkgs.jq}/bin/jq '[.. | objects | select(.protocol? == "TIER_1_IMMEDIATE_REPAIR")] | length' 2>/dev/null || echo 0)
      else
        echo "=== [$(date)] WARN: triage produced no decodable TOON; TIER 1 count stays 0 ===" >&2
      fi
      echo "System One System Triage: Evaluated scorecard with $TIER1_COUNT potential TIER 1 immediate repair item(s)."
    fi

    # The cascade runs weekly, on FORCE_RUN, or on a recorded failure. Why:
    # .agents/deploy/hosts/frieren.md §"Agent scheduler".
    DAY_OF_WEEK=$(date +%u) # 1=Mon, ..., 7=Sun
    SHOULD_RUN_CASCADE=0
    RUN_REASON=""

    if [ "''${FORCE_RUN:-0}" = "1" ] || [ "''${1:-}" = "--force" ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Manual on-demand trigger (--force / FORCE_RUN=1)"
    elif [ "$DAY_OF_WEEK" -eq 7 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Scheduled weekly comprehensive audit (Sunday)"
    elif [ "$FAILED_SYS" -gt 0 ] || [ "$FAILED_USER" -gt 0 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Active failed systemd units detected (sys: $FAILED_SYS, user: $FAILED_USER)"
    elif [ "$BTRFS_ERRS" -gt 0 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Btrfs device I/O or corruption errors detected ($BTRFS_ERRS errors)"
    elif [ "$BACKUP_FAILS" -gt 0 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Nightly backup service failure detected ($BACKUP_FAILS units failed)"
    elif [ "$UPGRADE_FAILED" -gt 0 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="NixOS autoUpgrade failure detected"
    elif [ "$GATUS_DOWN" -gt 0 ]; then
      SHOULD_RUN_CASCADE=1
      RUN_REASON="Gatus fleet monitor alert: service failure detected during 05:00 AM audit"
    fi

    if [ "$SHOULD_RUN_CASCADE" -eq 0 ]; then
      echo "=== [$(date)] Quiet Reflex Gate: System is 100% nominal (0 failed units, 0 Btrfs errors, all backups clean). Preserving AI tokens. ==="
      record_outcome quiet "0 failed units, 0 Btrfs errors, backups clean"
      exit 0
    fi

    # --- STEP 4: Agent Cascade Execution ---
    echo "=== [$(date)] Step 4: Trigger active ($RUN_REASON). Invoking Agent Cascade ==="
    ${agentCascadeScript}

    prompt="Please read SYSTEM.md in the current working directory, execute the health and maintenance audits, and update/refine SYSTEM.md in-place with current findings and status. Do not write HANDOFF.md or any handoff file — that channel is closed; open items belong in an xs turn or an AGENTS.nix note. System One decision pre-triage is available as TOON at /tmp/systemone-system-triage.toon ($TIER1_COUNT immediate items flagged); decode it with toon -d if you need JSON. Audit trigger reason: $RUN_REASON."

    if run_agent_cascade "$prompt"; then
      echo "=== [$(date)] System maintenance run finished. Pre-run snapshot preserved at $ARCHIVE_COPY ==="
      record_outcome ok "$RUN_REASON"
    else
      echo "=== [$(date)] WARN: All AI agent tiers failed. The outcome is recorded in $STATE_DIR/last-run; $SYSTEM_FILE is left untouched for the next run. ===" >&2
      record_outcome fallback "all agent tiers failed ($RUN_REASON)"
    fi
  '';

  # Four daytime slots clear of the 03:00-05:30 window, each an even share of the day's remaining
  # allowance (25/hour burst); a missed slot is not caught up. Design: .agents/deploy/hosts/frieren.md §"Agent scheduler" + note
  # image-daily-queue. Tools are prepended to PATH: cpg still lives in the user
  # profile, agy no longer does — the judge needs it from the closure or every
  # slot fails its verdict step.
  imageDailySlot = slot: total: reserve:
    pkgs.writeShellScript "image-daily-slot-${slot}" ''
      set -uo pipefail
      export PATH=${
        lib.makeBinPath [
          pkgs.jq
          pkgs.git
          pkgs.python3
          pkgs.curl
          pkgs.util-linux
          pkgs.findutils
          pkgs.coreutils
          pkgs.gnused
          pkgs.ffmpeg
          pkgs.bash
          pkgs.antigravity-cli
          # The manifest leg is Go now (tools/os); the slot's build_index
          # calls it from this closure rather than nix-building inside a timer.
          self.legacyPackages.${pkgs.stdenv.hostPlatform.system}.cli.image.daily
        ]
      }:"$PATH"
      export IMAGES_ROOT=/Volumes/data/pics/generated
      # The Go verbs' secretGet and the xs helper resolve credentials through
      # paths.sh, whose nixconfig_root() reads this. The apikeys plane has no
      # committed mirror, so `modules/secrets/apikeys.yaml` only exists in the
      # checkout — pointing here is what lets `publish` sign an upload from a
      # store-baked script.
      export NIXCONFIG_ROOT=${user.home}/Documents/nixconfig
      export STORYBOOK_DIR=${user.home}/Documents/storybook/lantern
      export SLOT=${slot}
      export RESERVE=${toString reserve}
      # A slot spends the queue first, then the standing roster with what the
      # cap has left, and publishes once: one manifest rewrite, and paths the
      # manifest already serves are not uploaded twice (note image-daily-queue).
      # The whole source root, not the one file: the script resolves its own
      # `../..` for the briefs and roster, and a lone store-baked script
      # resolves to `/`.
      daily=${../../.}/scripts/task/image-daily.sh
      ledger=$IMAGES_ROOT/ledger.jsonl
      rc=0
      # One pool, shared: a slot takes its even share of what the day has left
      # across the slots still to run, so an early hand-run batch lowers the later
      # slots instead of being spent twice. The share arithmetic is the script's
      # own (`share`): it translates the "unlimited" plan answer into a day count,
      # refreshes a stale session token once, and deals the same cap that
      # `task images:today` prints for the next slot.
      slots_left=$(( ${toString total} - ${toString slot} + 1 ))
      cap=$(${pkgs.bash}/bin/bash "$daily" share "$slots_left" 2>/dev/null || printf 1)
      case $cap in "" | *[!0-9]*) cap=1 ;; esac
      before=$(wc -l <"$ledger" 2>/dev/null || printf 0)
      CAP=$cap PUBLISH=0 ${pkgs.bash}/bin/bash "$daily" run || rc=$?
      after=$(wc -l <"$ledger" 2>/dev/null || printf 0)
      room=$(( cap - (after - before) ))
      # What the queue left is the roster's, less the reserve this slot keeps back:
      # the script deducts a reserve inside `run` only, so a row loop given the
      # leftover would spend it down to zero.
      spare=$(${pkgs.bash}/bin/bash "$daily" remaining 2>/dev/null || printf 0)
      case $spare in "" | *[!0-9]*) spare=0 ;; esac
      spare=$(( spare - ${toString reserve} ))
      [ "$spare" -lt 0 ] && spare=0
      [ "$room" -gt "$spare" ] && room=$spare
      if [ "$room" -gt 0 ]; then
        MAX_GEN=$room PUBLISH=0 ${pkgs.bash}/bin/bash "$daily" plates || rc=$?
      fi
      ${pkgs.bash}/bin/bash "$daily" publish || rc=$?
      exit $rc
    '';

  # A slot is a row: time, reserve, description; the wrapper stays shared.
  imageDailySlots = [
    {
      n = 1;
      at = "01:10";
      reserve = 0;
      desc = "Image queue 1/4 (01:10, past the UTC reset): due plates, judge, Cloudinary, manifest";
    }
    {
      n = 2;
      at = "07:00";
      reserve = 0;
      desc = "Image queue 2/4 (07:00): due plates, judge, Cloudinary, manifest";
    }
    {
      n = 3;
      at = "13:20";
      reserve = 0;
      desc = "Image queue 3/4 (13:20): due plates, judge, Cloudinary, manifest";
    }
    {
      n = 4;
      at = "21:20";
      reserve = 10;
      desc = "Image queue 4/4 (21:20, end of the day): queue and roster, reserve 10, Cloudinary, manifest";
    }
  ];

  # Batch jobs yield to interactive work: one profile, shared.
  lowImpactJob = {
    nice = 10;
    ioSchedulingClass = "best-effort";
  };

  imageDailySlotJobs = builtins.listToAttrs (map (s: {
      name = "image-daily-slot-${toString s.n}";
      value =
        {
          description = s.desc;
          schedule = "*-*-* ${s.at}:00";
          # Slots run oldest-first; the cap each takes is the day's leftover split
          # over the slots still to run (the `share` arithmetic in the wrapper).
          command = imageDailySlot (toString s.n) (builtins.length imageDailySlots) s.reserve;
          lockFile = "/tmp/image-daily.lock";
          persistent = false;
        }
        // lowImpactJob;
    })
    imageDailySlots);

  burgernasPoweroff = pkgs.writeShellScript "burgernas-poweroff" ''
    set -u
    NAS=devji@192.168.3.92
    KEY=/root/.ssh/id_ed25519
    SSH="${pkgs.openssh}/bin/ssh -i $KEY -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=5"
    # Only act when the NAS is up — a nightly error when it is already off
    # would be pure noise. NB: this unit's PATH has coreutils but NOT
    # `bash`, so use the absolute bash (a bare `bash -c` fails silently and
    # the check would always report the NAS offline).
    if ! timeout 5 ${pkgs.bash}/bin/bash -c 'cat < /dev/null > /dev/tcp/192.168.3.92/22' 2>/dev/null; then
      echo "BurgerNAS offline; nothing to power off."
      exit 0
    fi
    echo "BurgerNAS online at $(date -Is); powering off cleanly."
    $SSH "$NAS" "sudo /usr/syno/sbin/synopoweroff || sudo /sbin/poweroff" || true
  '';

  burgernasLibrarySync = pkgs.writeShellScript "burgernas-library-sync" ''
    set -eu
    SRC="/Volumes/data"
    # The host and the path stay separate values. Concatenated into one
    # string they were both pasted into the `mkdir` that runs on the NAS,
    # which created a literal `./devji@192.168.3.92:/volume1/...` tree in its
    # home while rsync then failed on the path that was never made.
    DEST_HOST="devji@192.168.3.92"
    # The one lane is the export, so the bytes must live here.
    # Why: [[flake/policies.nix#library-crosses-the-wire]]
    DEST_PATH="/volume1/peachcable"
    KEY="${user.home}/.ssh/id_ed25519"
    SSH="${pkgs.openssh}/bin/ssh -i $KEY -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=5"

    if ! timeout 5 ${pkgs.bash}/bin/bash -c 'cat < /dev/null > /dev/tcp/192.168.3.92/22' 2>/dev/null; then
      echo "BurgerNAS offline; skipping library sync."
      exit 0
    fi

    dirs="bin-x86 bin-aarch64 bin-script appimages"
    # rsync creates only the final component, so the tree root goes first.
    # The share already exists; this is a no-op there and a creation on a
    # fresh NAS.
    $SSH "$DEST_HOST" "mkdir -p '$DEST_PATH' '$DEST_PATH/bin-x86' '$DEST_PATH/bin-aarch64' '$DEST_PATH/bin-script' '$DEST_PATH/appimages'"
    for dir in $dirs; do
      [ -d "$SRC/$dir" ] || continue
      echo "=== [$(date -Is)] mirroring $dir ==="
      # -s (--protect-args) is required, not cosmetic: the remote path
      # contains a space, and without it the *remote* shell splits it.
      # --no-perms because DSM's shared folders are ACL-managed and chmod
      # on the directory itself fails with EPERM, turning a successful
      # transfer into rsync exit 23.
      ${pkgs.rsync}/bin/rsync -azs --delete --partial --no-perms \
        --exclude '.rejected' \
        --exclude '@eaDir' \
        --exclude '.DS_Store' \
        --rsync-path=/usr/bin/rsync \
        -e "$SSH" \
        "$SRC/$dir/" "$DEST_HOST:$DEST_PATH/$dir/"
    done
    ${pkgs.rsync}/bin/rsync -qs --no-perms -e "$SSH" "$SRC/.library.tsv" "$DEST_HOST:$DEST_PATH/.library.tsv" || true
    echo "=== [$(date -Is)] Library mirror finished. ==="
  '';

  # One skeleton per job: a Type=oneshot service under a Persistent timer (no daemon, no crash-loop class).
  mkTimerJob = systemdJobs.mkTimerJob {Type = "oneshot";};

  scheduledJobs = {
    # Safety net for a forgotten manual session: DSM powers the NAS off at 04:00 on its own.
    burgernas-poweroff = mkTimerJob {
      description = "Power off BurgerNAS if online (daily safety net)";
      timerDescription = "Daily BurgerNAS power-off safety net (22:45)";
      onCalendar = "*-*-* 22:45:00";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig.ExecStart = burgernasPoweroff;
    };

    # A non-Nix machine reaches the library while frieren is off; rejected downloads are not library material.
    burgernas-library-sync = mkTimerJob {
      description = "Weekly mirror of the portable tool library to BurgerNAS";
      timerDescription = "Weekly mirror of the portable tool library to BurgerNAS";
      onCalendar = "Sun *-*-* 03:32:00";
      # Before the 03:40 push, never after it — the edge named a unit starting 8 min later.
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig = {
        User = "devji";
        Group = "users";
        ExecStart = burgernasLibrarySync;
      };
    };

    # A backup that is never restored is a hypothesis.
    restic-drill = mkTimerJob {
      description = "restic repository check + sampled restore drill";
      timerDescription = "Weekly restic restore drill";
      onCalendar = "Sun *-*-* 06:30:00";
      randomizedDelaySec = "15min";
      path = [pkgs.coreutils pkgs.findutils];
      serviceConfig.ExecStart = resticDrill;
    };

    # The lumi offsite lane's drill, inside the BurgerNAS wake window the 02:30
    # burgernas backup already opens: the NAS is awake, and a failed wake
    # fails the drill loudly, which is the honest signal. Until the sudoers pin
    # on lumi lands the drill reports zero-snapshots and exits green.
    restic-drill-lumi = mkTimerJob {
      description = "lumi offsite repository check + sampled restore drill";
      timerDescription = "Weekly lumi offsite restore drill";
      onCalendar = "Sun *-*-* 03:50:00";
      path = [pkgs.coreutils pkgs.findutils];
      serviceConfig.ExecStart = resticDrillLumi;
    };

    # Frieren cannot embed its own index at 15 W, so the monthly batch runs on Eisen.
    qmd-eisen-embed-sync = mkTimerJob {
      description = "Monthly QMD vector embedding synchronization to Eisen via WoL";
      timerDescription = "Monthly QMD vector embedding sync to Eisen";
      onCalendar = "*-*-01 02:00:00";
      randomizedDelaySec = "10min";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig = {
        User = user.name;
        Group = "users";
        WorkingDirectory = "${user.home}/Documents/nixconfig";
        ExecStart = "${qmdEisenEmbedSync}/bin/qmd-eisen-embed-sync";
      };
    };

    kg-ontology-check = mkTimerJob {
      description = "Knowledge graph against flake/ontology.nix";
      timerDescription = "Nightly knowledge-graph ontology gate";
      onCalendar = "*-*-* 02:35:00";
      randomizedDelaySec = "120s";
      serviceConfig = {
        User = user.name;
        Group = "users";
        WorkingDirectory = "${user.home}/Documents/nixconfig";
        ExecStart = "${config.nix.package}/bin/nix build --no-link --builders \"\" .?submodules=1#checks.${pkgs.system}.ontology";
        Nice = 10;
        IOSchedulingClass = "idle";
      };
    };

    # Daily, after the 04:00 autoUpgrade and clear of 03:00-05:30: task agents:turns:fuse.
    turns-fuse = mkTimerJob {
      description = "Project agent turns and notes into frieren's fleet database";
      timerDescription = "Daily turn fusion into the fleet database";
      onCalendar = "*-*-* 06:20:00";
      randomizedDelaySec = "5min";
      path = [pkgs.jq pkgs.git pkgs.coreutils];
      serviceConfig = {
        User = user.name;
        Group = "users";
        WorkingDirectory = "${user.home}/Documents/nixconfig";
        ExecStart = turnsFuse;
        Nice = 10;
        IOSchedulingClass = "idle";
      };
    };
  };
in {
  imports = [
    (import ../../modules/profiles/microvm-host.nix {
      inherit pkgs;
      natExternalInterface = "enp1s0";
      bridgeAddress = "192.168.83.1/24";
    })
    self.modules."services.fleet-monitors"
    self.modules."services.downloads-sort"
    self.modules."services.steam-cache"
    self.modules."services.agent-scheduler"
    self.modules."services.btrfs-watchdog"
    self.modules."services.uds-static-bridge"
    self.modules."services.ups-simulation-drill"
    # paperless-watchdog followed paperless to delphi (hosts/delphi/configuration.nix)
    self.modules."services.kiwix-watchdog"
    self.modules."services.postgres-pgvector-audit"
    self.modules."services.fleet-session-reaper"
    self.modules."services.postgres-backup-drill"
    self.modules."services.postgres-upgrade"
    self.modules."services.flake-advisory-audit"
    self.modules."services.tls-cert-watchdog"
    self.modules."services.systemone-decision"
    self.modules."services.fleet-governor"
  ];

  # Checks are declarative on delphi since 2026-11-04 (`services.fleetMonitors`
  # in hosts/delphi/configuration.nix); what remains here is the alert sink.
  # Staging is a waiting room: downloads land in /srv/data/downloads and
  # scripts/task/sort-downloads.sh sorts them, an unclassifiable item leaving the
  # unit failed rather than guessed into arr/ or isos/ (docs/storage-taxonomy.md).
  services.downloadsSort = {
    enable = true;
    interval = "hourly";
    # Extension and kind rules place the common case; a model is asked only when
    # they cannot, and only from a fixed list of destinations. It needs the
    # TypeSafe key, which lives in the rendered secrets tree for this host.
    classify = true;
    classifyPath = "/home/devji/.local/bin";
    classifyEnvironment = "/run/secrets/rendered/hermes.env";
  };

  # Steam content cache on the USB flash tier: 331 MB/s sequential and 236 MB/s
  # across 8 readers, against 76/67 on the spindle that serves Jellyfin — and
  # the WAN it replaces measures 5-7 MB/s. 70 GB holds Dota 2 plus a season of
  # deltas and leaves the tier's own scratch room.
  services.steamCache = {
    enable = true;
    cacheDir = "/mnt/flash-cache/steam-cache";
    # Must exceed the largest single install, not just "most of it": at a cap
    # below Dota 2's own size, the LRU would evict chunks of the build a client
    # is still pulling and hand it misses for what it just fetched. 100 GB
    # leaves ~18 GB of the 118.5 GB tier for transcode/thumb scratch.
    maxSize = "100g";
    # Why: docs/steam-cache.md §"Steering, and the shape that broke matchmaking" —
    # `content` names only the download CDNs, so `cm-*` resolves publicly by construction;
    # a zone record caught the connection manager and broke matchmaking.
    dnsSteer = "content";
    dnsSteerDomains = ["cache9-fra1.steamcontent.com"];
    prefill = {
      # The pin a fill needs lives in the unit itself (`BindReadOnlyPaths` over the four
      # resolver files, in this unit's mount namespace only), so this window no longer
      # needs the zone-wide `address=` override that broke Dota matchmaking — LAN DNS is
      # untouched before, during and after a run.
      enable = true;
      calendar = "02:00";
      # Above one cold app, not just the nightly delta: a 3h cap would truncate a first
      # fill every night. 02:00 + 6h still ends before 08:00; numbers in docs/steam-cache.md.
      maxRuntime = "6h";
      # Both platforms, because this LAN has both: one invocation covers each
      # (`--os linux windows`, 13 depots), and both sets are now stored. Measurements
      # and the percentage-vs-clock story: docs/steam-cache.md §"The percentage is not a clock".
      oses = [
        "linux"
        "windows"
      ];
    };
  };

  # gatus is retired here as of 2026-11-04. Its checks moved to delphi's
  # `services.fleetMonitors` and are probed across the tailnet; this host keeps
  # only the alert sink. The SimpleX identity that receives the fleet's messages
  # lives in this host's `~/.simplex`, so the bridge stays and binds the tailnet
  # address space — the exposure registry opens 5226 on tailscale0 alone.
  services.fleetMonitors = {
    enable = true;
    gatus.enable = false;
    alerting.address = "0.0.0.0";
  };

  services.smartd = {
    enable = true;
    autodetect = true;
    notifications.mail.enable = false; # no MTA configured; see header
  };

  services.scrutiny = {
    enable = true;
    collector.enable = true; # weekly metric collector (default timer)
    settings.web.listen.port = 8124;
  };

  # Story: note idle-service-modules — Scrutiny 0.9.5 panics at startup without
  # InfluxDB (measured 264 restarts, smart.frieren.lan 502, 2026-11-11), so the
  # retirement narrowed instead of disabling: 127.0.0.1 only (HC-7).
  services.influxdb2.settings.http-bind-address = "127.0.0.1:8086";

  # --- Vaultwarden: offloaded to delphi 2026-11-02 ----------------------------
  # Runs on delphi (hosts/delphi/vaultwarden.nix) behind this host's
  # `vault.frieren.lan` vhost; live data arrives from /srv/backup/offload/vaultwarden.
  # The restore block is one module in that file — .agents/deploy/hosts/delphi.md.

  systemd.tmpfiles.rules = [
    # 0755 (not 0700): the postgres user must be able to TRAVERSE /srv/backup
    # to reach its own 0700 subdirectory, or its backups fail.
    "d /srv/backup 0755 root root -"
    # Pre-move copy restic still snapshots; keep its orphaned uid untouched.
    "d /srv/backup/vaultwarden 0700 - - -"
    # delphi's agent-turn dumps land here over rsync, so the receiving side runs
    # as devji and must own the directory — /srv/backup itself is root-owned and
    # 0755, which is enough to traverse and not enough to create anything.
    "d /srv/backup/agent-turns 0750 ${user.name} users -"
    # The scheduled audit's outcome record: written by the user unit
    # `agy-nightly-system`, read by the sentinel (root, with ProtectHome), which
    # degrades the host when the newest outcome is `fallback`.
    "d /var/lib/agy-system 0755 ${user.name} users -"
  ];

  services.postgresqlBackup = {
    enable = true;
    databases = ["immich"];
    location = "/srv/backup/postgresql";
    startAt = "*-*-* 02:00:00"; # first producer of the night chain — snapshot order asserted below
  };

  # Pin and migration sequence: docs/ops/postgres-19-upgrade-plan.md
  services.postgresql.package = pkgs.postgresql_19;
  # The upgrade script retires with the migration: it refuses a target that is
  # the running major, and /var/lib/postgresql/19 is the live cluster now.

  # Same opt-in as delphi — hosts/delphi/backups.nix postgresql.settings.
  services.postgresql.settings.autovacuum_max_parallel_workers = 2;

  sops.secrets.restic-password = {
    mode = "0400";
  };

  services.restic.backups.frieren-local = {
    initialize = true;
    repository = "/srv/backup/restic";
    passwordFile = config.sops.secrets.restic-password.path;
    paths = [
      "/srv/private/home-assistant"
      "/srv/private/plex"
      "/srv/private/zigbee2mqtt"
      "/var/lib/immich"
      "/var/lib/paperless"
      "/var/lib/vaultwarden"
      "/var/lib/audiobookshelf"
      "/srv/backup/postgresql"
      "/srv/backup/vaultwarden"
      # Pushed from delphi at 02:05 and shipped by this snapshot 85 min later:
      # the turn store has no other copy, and it is the fleet's shared memory.
      "/srv/backup/agent-turns"
      # The live copies of the services that moved to delphi: paperless, the
      # vault and anki, pushed at 02:15 by services.offloadBridge there. The
      # trees above still hold the pre-move state, which is what a switch-back
      # restores from — keeping both is the point.
      "/srv/backup/offload"
    ];
    # NOTE: /var/lib/postgresql intentionally excluded — see header.
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00"; # before the 04:00 autoUpgrade
      Persistent = true;
      RandomizedDelaySec = "10min";
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 5"
      "--keep-monthly 12"
    ];
  };

  # Pushes encrypted & deduplicated snapshots of Sandy, user documents, and stateful databases to
  # BurgerNAS: fires 02:30, after the producers it snapshots (asserted below, 02:00-02:20)
  # and 90 minutes before the fixed 04:00 poweroff — the 03:40 slot could never hold a
  # measured 52-89 min run (burgernas-window-decision-2026-12-04). Frieren pushes, so
  # the 512MB NAS only runs sftp-server.
  services.restic.backups.frieren-burgernas = {
    initialize = true;
    repository = "sftp:devji@192.168.3.92:/volume1/backup/frieren/restic";
    passwordFile = config.sops.secrets.restic-password.path;
    extraOptions = [
      "sftp.command=${burgernasSftp}"
    ];
    paths = [
      "/srv/private/Sandy"
      "/srv/data/documents"
      "/srv/data/projects"
      "/srv/data/security"
      "/srv/backup/postgresql"
      "/srv/backup/vaultwarden"
      "/var/lib/immich"
      "/var/lib/paperless"
      "/srv/private/home-assistant"
      "/srv/private/zigbee2mqtt"
      "/srv/backup/agent-turns"
      "/srv/backup/offload"
    ];
    timerConfig = {
      OnCalendar = "*-*-* 02:30:00";
      Persistent = true;
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
      "--keep-yearly 2"
    ];

    # Lumi backup pull lane: the recipe is scripts/task/lumi-control.sh, the contract
    # hosts/lumi.nix "Backup feasibility". /run staging keeps sops material off disk.
    backupPrepareCommand = ''
      # Wake the vault over WoL — at 02:30 the DSM 03:25 schedule wake is an hour away,
      # so this send does the boot every night and the auth probe below absorbs the boot
      # race; the lumi-offsite lane's own 02:30 WoL shares the same wake.
      ${pkgs.wakeonlan}/bin/wakeonlan -i 192.168.3.255 90:09:D0:06:C1:EE 2>/dev/null \
        || ${pkgs.wakeonlan}/bin/wakeonlan 90:09:D0:06:C1:EE 2>/dev/null \
        || echo "WoL send failed — the probe below is now the only hope; the DSM wake is an hour off"

      # Verify BurgerNAS is reachable — a cold DS220j boot takes minutes, so
      # the wait is longer than the schedule-wake probe this used to be.
      echo "Waiting for BurgerNAS SSH (192.168.3.92:22) to become reachable..."
      # NOTE: this runs inside the restic unit, whose PATH carries openssh and
      # coreutils but NOT `bash`. Invoke bash by absolute path.
      ONLINE=0
      for i in $(seq 1 150); do
        if timeout 3 ${pkgs.bash}/bin/bash -c 'cat < /dev/null > /dev/tcp/192.168.3.92/22' 2>/dev/null; then
          echo "BurgerNAS SSH port 22 open after $((i * 2))s."
          ONLINE=1
          break
        fi
        sleep 2
      done

      if [ "$ONLINE" -ne 1 ]; then
        echo "ERROR: BurgerNAS SSH unreachable within 300s (WoL missed and the NAS did not wake itself?)" >&2
        exit 1
      fi

      # TCP-open is not auth-ready: on a cold DS220j sshd binds ~45s before it
      # can answer a key exchange (the user homes live on the still-mounting
      # /volume1), so a backup that starts at port-open dies at the handshake.
      # Probe auth itself, same identity the sftp.command uses, BatchMode so a
      # password prompt can never hang the unit unattended.
      echo "Port open — probing SSH auth as devji@192.168.3.92..."
      AUTH=0
      for i in $(seq 1 30); do
        if timeout 10 ${pkgs.openssh}/bin/ssh             -i /root/.ssh/id_ed25519             -o BatchMode=yes             -o StrictHostKeyChecking=accept-new             devji@192.168.3.92 true 2>/dev/null; then
          echo "SSH auth ready after $((i * 5))s of probing."
          AUTH=1
          break
        fi
        sleep 5
      done

      if [ "$AUTH" -ne 1 ]; then
        echo "ERROR: BurgerNAS port open but key auth rejected for 150s — not a boot race, the key itself is broken." >&2
        exit 1
      fi
    '';
    backupCleanupCommand = ''
      echo "=== [$(date)] BurgerNAS backup finished. NAS will shut down at DSM scheduled 04:00. ==="
    '';
  };

  # Preceded by modules/services/agent-turns.nix 02:05 and modules/services/offload-bridge.nix 02:15.
  assertions = let
    # Minutes after midnight from a daily `HH:MM:SS` timer; unreadable answers null and fails.
    minutesOf = calendar: let
      hm = lib.splitString ":" (lib.last (lib.splitString " " calendar));
      digits = s: let
        m = builtins.match "0*([0-9]+)" s;
      in
        if m == null
        then null
        else lib.toInt (builtins.head m);
      h = digits (builtins.elemAt hm 0);
      m =
        if builtins.length hm >= 2
        then digits (builtins.elemAt hm 1)
        else null;
    in
      if h == null || m == null
      then null
      else h * 60 + m;
    snapshot = minutesOf config.services.restic.backups.frieren-burgernas.timerConfig.OnCalendar;
    producers = {
      postgresql = minutesOf config.services.postgresqlBackup.startAt;
      turns = 2 * 60 + 5;
      offload = 2 * 60 + 15;
    };
    early = lib.filterAttrs (_: at: snapshot == null || at == null || snapshot <= at) producers;
  in [
    {
      assertion = early == {};
      message = ''
        the burgernas snapshot fires before a producer it carries: ${toString snapshot} minutes after
        midnight is not after ${lib.concatStringsSep ", " (lib.mapAttrsToList (n: at: "${n} ${toString at}") early)} —
        the offsite copy would be a day old (note burgernas-snapshot-ordering-inversion).
      '';
    }
  ];

  services.restic.backups.lumi-offsite = {
    initialize = true;
    repository = "sftp:devji@192.168.3.92:/volume1/backup/lumi/restic";
    passwordFile = config.sops.secrets.restic-password.path;
    extraOptions = [
      "sftp.command=${burgernasSftp}"
    ];
    paths = ["/run/lumi-pull"];
    timerConfig = {
      OnCalendar = "*-*-* 02:30:00";
      Persistent = true;
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    backupPrepareCommand = ''
      ${pkgs.wakeonlan}/bin/wakeonlan -i 192.168.3.255 90:09:D0:06:C1:EE 2>/dev/null \
        || ${pkgs.wakeonlan}/bin/wakeonlan 90:09:D0:06:C1:EE 2>/dev/null \
        || echo "WoL send failed — relying on the NAS's own wake"
      ONLINE=0
      for i in $(seq 1 150); do
        if timeout 3 ${pkgs.bash}/bin/bash -c 'cat < /dev/null > /dev/tcp/192.168.3.92/22' 2>/dev/null; then
          ONLINE=1
          break
        fi
        sleep 2
      done
      if [ "$ONLINE" -ne 1 ]; then
        echo "ERROR: BurgerNAS SSH unreachable within 300s" >&2
        exit 1
      fi

      # Same auth-ready probe the frieren-burgernas prepare carries, and needed
      # more here: at 02:30 the DSM 03:25 self-wake is an hour away, so the WoL
      # cold boot is this lane's normal path — sshd binds ~45s before it can
      # answer a key exchange and a restic sftp that starts at port-open dies
      # at the handshake. Same identity burgernasSftp uses, BatchMode so a
      # password prompt can never hang the unit unattended.
      echo "Port open — probing SSH auth as devji@192.168.3.92..."
      AUTH=0
      for i in $(seq 1 30); do
        if timeout 10 ${pkgs.openssh}/bin/ssh \
            -i /root/.ssh/id_ed25519 \
            -o BatchMode=yes \
            -o StrictHostKeyChecking=accept-new \
            devji@192.168.3.92 true 2>/dev/null; then
          echo "SSH auth ready after $((i * 5))s of probing."
          AUTH=1
          break
        fi
        sleep 5
      done

      if [ "$AUTH" -ne 1 ]; then
        echo "ERROR: BurgerNAS port open but key auth rejected for 150s — not a boot race, the key itself is broken." >&2
        exit 1
      fi

      # Swap only on success, so a dropped stream never snapshots a partial tree.
      rm -rf /run/lumi-pull.new
      mkdir -p /run/lumi-pull.new
      # pipefail is load-bearing, not hygiene: the `if` otherwise tests only
      # tar's exit, so an ssh that fails at teardown after the archive closed —
      # or any tar-success/ssh-failure combination — reports success and the
      # snapshot proceeds on a stream whose transport failed. With it, a
      # refused sudo (the state while the pin is unapplied) aborts the run at
      # the prepare instead of writing anything. The host comes from the
      # compiled inventory, never a literal: the file is the fleet's one truth.
      set -o pipefail
      if ${pkgs.openssh}/bin/ssh -i /home/devji/.ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=15 \
          -o StrictHostKeyChecking=accept-new devji@${config.fleet.inventory.hosts.lumi.network.tailscale_ip} \
          'sudo -n /usr/bin/tar -cz -C / --ignore-failed-read etc/nix etc/cloudflared etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub var/lib/tailscale home/devji/.zeroclaw home/devji/vaults/personal home/devji/.config home/devji/.ssh/authorized_keys' \
        | ${pkgs.gnutar}/bin/tar -xz -C /run/lumi-pull.new; then
        rm -rf /run/lumi-pull
        mv /run/lumi-pull.new /run/lumi-pull
        echo "lumi pull staged: $(du -sh /run/lumi-pull | cut -f1)"
      else
        echo "ERROR: lumi tar pull failed — snapshot aborted, staging untouched" >&2
        rm -rf /run/lumi-pull.new
        exit 1
      fi
    '';
    backupCleanupCommand = "rm -rf /run/lumi-pull";
  };

  # Scheduled jobs: `scheduledJobs` (let block) emits one Type=oneshot service
  # and its driving timer per entry — one skeleton for all six jobs.
  systemd.services =
    [
      (scheduledJobs |> lib.mapAttrs (_: job: job.service))
      {
        # The 30 G store sits on the data pool, outside the unit's StateDirectory, so
        # systemd never chowns it; `ollama` is a dynamic user whose uid moved off the
        # tree (976 -> 61547) and 0.40.4's `mkdir models/manifests-v2` started failing.
        # `+` runs this as root, before the service user is switched to.
        ollama.serviceConfig.ExecStartPre = "+${pkgs.coreutils}/bin/chown -R ollama:ollama /Volumes/data/ollama";
      }
      {
        influxdb2.serviceConfig.TimeoutStartSec = "5min";
      }
    ]
    |> lib.mergeAttrsList;
  systemd.timers = scheduledJobs |> lib.mapAttrs (_: job: job.timer);

  # The interactive remote-control gateway is retired — the cascade drives
  # `agy -p` headless. Unit preserved at hosts/frieren/agy-daemon-web.shadow.nix.

  # Declarative Agent Scheduler (EXP-016)
  services.agentScheduler = {
    enable = true;
    jobs =
      {
        # KEEP (deep-slash review): load-bearing — fleetSentinel.auditRecord in
        # hosts/frieren/configuration.nix reads its verdict file; stale pages, task ops:health.
        agy-nightly-system = {
          description = "Trigger-gated system health audit (Mon-Sat brief check, Sunday full scorecard)";
          schedule = "*-*-* 05:00:00";
          command = agySystemRunner;
        };
        audible-phased-liberation =
          {
            description = "Scheduled nightly batch Audible liberation (00:00-02:50 CEST, 50 GB limit, 170m timeout)";
            schedule = "*-*-* 00:00:00";
            command = makeAudibleBatchLiberation {
              name = "audible-nightly-liberation";
              timeoutSecs = 10200; # 170 min, hard cutoff at 02:50 before 03:00 backup window
              limitGb = 50;
              windowDesc = "Nightly 00:00-02:50 CEST";
              nice = null;
            };
            lockFile = "/tmp/audible-liberation.lock";
          }
          // lowImpactJob;
      }
      // imageDailySlotJobs;
  };

  # The governor unit. Why: .agents/deploy/hosts/frieren.md §"Agent scheduler".
  services.fleetGovernor = {
    enable = true;
    schedule = "hourly";
    autoRepair = true;
    allowSystem2 = false; # Strictly preserves weekly System 2 quota
  };

  # Declarative Btrfs silent corruption & device error watchdog (Consolidated into fleetGovernor)
  services.btrfsWatchdog.enable = false;

  # Hardware UPS simulation drill and battery telemetry (EXP-029)
  # Inspects Lenovo battery health, runtime modeling, and UPower clean poweroff thresholds.
  services.upsSimulationDrill = {
    enable = true;
    minHealthPercent = 60;
    criticalPercent = 5;
  };

  # Paperless' ingestion watchdog moved with the service to delphi
  # (hosts/delphi/configuration.nix); there is nothing here left to probe.

  # Declarative Kiwix offline library integrity & search probe (Consolidated into fleetGovernor)
  services.kiwixWatchdog.enable = false;

  # Declarative PostgreSQL vector indexing health & vacuum drill (Consolidated into fleetGovernor)
  services.postgresPgvectorAudit.enable = false;

  # Declarative SSH bastion & inactive session reaper (EXP-046)
  # Sweeps orphaned session scopes and idle remote SSH sessions (> 4h) while preserving tmux/screen/agy.
  services.fleetSessionReaper = {
    enable = true;
    maxIdleHours = 4;
    ignoredUsers = [];
    preserveMultiplexers = true;
    dryRun = false;
    schedule = "hourly";
  };

  # Declarative PostgreSQL logical backup verification drill (EXP-042)
  # Ephemerally restores nightly pg_dump snapshots to verify recoverability and row counts.
  services.postgresBackupDrill = {
    enable = true;
    backupDir = "/srv/backup/postgresql";
    databases = ["immich"];
    assertMinimumTables = 20;
    schedule = "Sun *-*-* 06:00:00"; # strictly after 03:00-05:30 backup window
  };

  # Declarative flake lock drift & security advisory audit unit (Consolidated into fleetGovernor)
  services.flakeAdvisoryAudit.enable = false;

  # Autonomous Nginx SSL/TLS Certificate Expiry Watchdog (Consolidated into fleetGovernor)
  services.tlsCertWatchdog.enable = false;

  # System One Decision Engine CLI & Service (Julia-1 & Laya)
  services.systemoneDecision = {
    enable = true;
    defaultModel = "julia-1";
    installCli = true;
  };

  # Ollama Local AI & Cloud Model Proxy Service (revived on frieren)
  # Connects to state & model repository on HDD data pool (/Volumes/data/ollama)
  services.ollama = {
    enable = true;
    home = "/Volumes/data/ollama";
    modelsDir = "/Volumes/data/ollama/models";
    host = "127.0.0.1";
    openFirewall = false;
  };

  # Ephemeral MicroVM Sandbox SSH Client Configuration (EXP-102)
  # Eliminates known_hosts collisions and prompts for ephemeral test VMs
  # `~/.ssh/known_hosts_canary`, not /var/lib/microvms/.known_hosts: that directory
  # belongs to the microvm runner user (0755), so a non-root login could not write
  # its host key there and ssh failed on the pin while reporting only a key error.
  # The separate file still keeps ephemeral guests out of the real known_hosts.
  programs.ssh.extraConfig = ''
    Host frieren-canary
      HostName ${config.fleet.inventory.hosts.frieren-canary.network.lan_ip}
      User ${user.name}
      StrictHostKeyChecking accept-new
      UserKnownHostsFile ~/.ssh/known_hosts_canary
      IdentityFile ~/.ssh/id_ed25519
      ConnectTimeout 3

    Host 192.168.83.* testvm
      User devji
      StrictHostKeyChecking accept-new
      UserKnownHostsFile ~/.ssh/known_hosts_canary
      IdentityFile ~/.ssh/id_ed25519
      ConnectTimeout 3
  '';

  # User and permissions for MicroVM tap interfaces & KVM access
  users.users.microvm = {
    isSystemUser = true;
    group = "kvm";
    description = "MicroVM runner daemon user";
  };
  users.users.devji.extraGroups = ["kvm"];
}

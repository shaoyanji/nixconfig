# fleet-sentinel — the closed loop for "did the config actually work?".
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.fleetSentinel;

  systemWatched = cfg.watchUnits |> builtins.filter (u: u.user == null) |> builtins.catAttrs "unit";
  userWatched = cfg.watchUnits |> builtins.filter (u: u.user != null);
  watchUsers = userWatched |> builtins.catAttrs "user" |> lib.unique;
  watchedUnits = systemWatched ++ (userWatched |> map (u: "user@${u.user}:${u.unit}"));

  # Space-delimited for the shell loop below; empty is harmless (`case " " in`).
  IGNORE = lib.concatStringsSep " " cfg.ignoreFailedUnits;

  PEER_MAX_BY_HOST =
    cfg.ingest.peerMaxAgeHoursByHost
    |> lib.mapAttrsToList (h: m: "${h}=${toString m}")
    |> lib.concatStringsSep " ";

  ingestPackage = pkgs.buildGoModule {
    pname = "fleet-sentinel-ingest";
    version = "0.1.0";
    src = ./fleet-sentinel-ingest;
    vendorHash = null;
    meta = {
      description = "Bearer-checked UNIX-socket receiver for pushed sentinel status";
      mainProgram = "fleet-sentinel-ingest";
    };
  };

  pushUrlEffective =
    if cfg.ingest.enable && cfg.push.url != ""
    then let
      parts = lib.splitString "/" cfg.push.url;
    in "${builtins.elemAt parts 0}//127.0.0.1/${lib.concatStringsSep "/" (lib.drop 3 parts)}"
    else cfg.push.url;

  collect = pkgs.writeShellApplication {
    name = "fleet-sentinel-collect";
    runtimeInputs = with pkgs; [coreutils gnugrep gawk jq systemd findutils curl];
    text = ''
      set -uo pipefail

      ROOT="${cfg.stateDir}"
      WWW="$ROOT/www"
      LEDGER="$ROOT/ledger.jsonl"
      # Both live in www/ so nginx's single `/sentinel/` alias serves the
      # dashboard, the JSON body gatus asserts on, and the machine gate.
      STATUS="$WWW/status.json"
      HEALTH="$WWW/health.txt"

      mkdir -p "$WWW"
      chmod 0755 "$ROOT" "$WWW"

      # `hostname` is not in coreutils (it is inetutils/net-tools); /etc/hostname
      # is always present on NixOS and needs no extra runtime input.
      HOST="$(cat /etc/hostname)"
      HOST="''${HOST%%.*}"
      REASONS=()
      FAILED_UNITS=()
      # Assigned rather than used inline: a `case` on a literal word trips
      # SC2194, and writeShellApplication fails the build on any finding.
      IGNORE_UNITS="${IGNORE}"

      # `absent` means "not installed on this host" and is neutral by design, so
      # a host with no systemd manager would answer `absent` for every watched
      # unit and its verdict would read `ok` — a blind host claiming clean jobs.
      # The test is the directory, not `command -v systemctl`: systemd's binaries
      # arrive through this script's own runtimeInputs, so a nix-darwin or
      # container host has them on PATH and only /run/systemd/system proves a
      # manager is there to answer.
      UNIT_OBSERVER="systemd"
      if [ ! -d /run/systemd/system ]; then
        UNIT_OBSERVER="none"
        REASONS+=("unit-status-unobservable")
      fi

      # A dbus answer that never arrives must not cost the run: six starts
      # timed out in two days when one query blocked (measured 2026-11-29),
      # and a collector that cannot finish reports nothing at all.
      sctl() { timeout 10 systemctl "$@"; }

      # The verdict steps a fixture can run without a systemd manager — the
      # bad-setting scan and the state rule — live in a file, not in this string:
      # tests/fleet-sentinel-bad-units/run.sh sources exactly that file, so the
      # shipped logic is the tested logic.
      FLEET_SENTINEL_USER_UNITS="${
        if cfg.collectUserUnits
        then "1"
        else "0"
      }"
      ${builtins.readFile ./fleet-sentinel-verdict.sh}

      while IFS= read -r line; do
        [ -n "$line" ] || continue
        # Column 1, not 2: `--plain --no-legend` prints `UNIT LOAD ACTIVE SUB
        # DESCRIPTION`, so $2 is the literal word `loaded` — which meant the
        # `ignoreFailedUnits` list could never match and the ledger reported a
        # unit named "loaded" (found 2026-10-29 via the BurgerNAS mount).
        unit="$(printf '%s' "$line" | awk '{print $1}')"
        # The collector itself is allowed to be the only failed thing while it
        # is still starting; do not let a self-transition flap the loop.
        [ "$unit" = "fleet-sentinel.service" ] && continue
        # A unit that fails BY DESIGN is not a degradation. The BurgerNAS cold
        # vault is powered on demand, so its automount timing out while the NAS
        # sleeps says nothing about this host; counting it marked frieren
        # degraded and paged on a monitor that was only reporting a dependency we
        # had deliberately left off.
        case " $IGNORE_UNITS " in
          *" $unit "*) continue ;;
        esac
        # A session scope or a slice is a cgroup, not a unit of this config:
        # nothing in this repo can answer for a login whose process exited
        # nonzero, and counting it paged on a session that had already ended.
        failed_unit_candidate "$unit" || continue
        FAILED_UNITS+=("$unit")
      done < <(sctl list-units --state=failed --no-legend --plain --no-pager 2>/dev/null || true)

      ${lib.optionalString cfg.collectUserUnits ''
        # The loop above runs in the SYSTEM manager, so it cannot see
        # `~/.config/systemd/user`. That gap is why a vdirsyncer unit could fail
        # every 15 minutes for three days, and a keepalive fail 104 times, while
        # this collector reported `ok`. Query each logged-in user's manager; a
        # user whose manager is not running is skipped, not a fault.
        while IFS= read -r who; do
          [ -n "$who" ] || continue
          while IFS= read -r uline; do
            [ -n "$uline" ] || continue
            uunit="$(printf '%s' "$uline" | awk '{print $1}')"
            [ -n "$uunit" ] || continue
            # Either the bare name or the qualified one can retire a unit that
            # fails by design, so an ignore list does not have to know the host.
            case " $IGNORE_UNITS " in
              *" $uunit "*) continue ;;
              *" user@$who:$uunit "*) continue ;;
            esac
            failed_unit_candidate "$uunit" || continue
            FAILED_UNITS+=("user@$who:$uunit")
          done < <(sctl --user -M "$who@.host" list-units --state=failed --no-legend --plain --no-pager 2>/dev/null || true)
        done < <(loginctl list-users --no-legend 2>/dev/null | awk '{print $2}' || true)
      ''}

      if [ "''${#FAILED_UNITS[@]}" -gt 0 ]; then
        REASONS+=("failed-units:''${#FAILED_UNITS[@]}")
      fi

      # A unit systemd cannot load is invisible twice over: `--state=failed` never
      # lists it (it never starts) and a `watchUnits` entry reads `Result`, which
      # is empty because nothing ran. vdirsyncer.service sat `bad-setting` for 8 h
      # on delphi while this collector reported `ok`, so the verdict reads LOAD.
      BAD_UNITS=()
      if [ "$UNIT_OBSERVER" = "systemd" ]; then
        collect_bad_setting_verdict
      fi

      # One watched-unit query apiece serialized several capped dbus waits during
      # the backup window and cost the whole sample. Ask once, then parse: a
      # positive not-found is absent, and an unanswered unit stays unknown.
      declare -A UNIT_RESULTS=()
      remember_unit_state() {
        local unit="$1" load="$2" active="$3" result="$4"
        [ -n "$unit" ] || return 0
        # Journal-first verdict: [[tests/fleet-sentinel-bad-units/run.sh]]
        UNIT_RESULTS["$unit"]="$(watch_unit_verdict "$unit" "$load" "$active" "$result" system)"
      }
      if [ "$UNIT_OBSERVER" != "systemd" ]; then
        for u in ${lib.escapeShellArgs (watchedUnits ++ ["-"])}; do
          [ "$u" = "-" ] && continue
          UNIT_RESULTS["$u"]="unobservable"
        done
      fi
      ${lib.optionalString (watchedUnits != []) ''
        if [ "$UNIT_OBSERVER" = "systemd" ]; then
          unit=""
          load=""
          active=""
          result=""
          while IFS= read -r line; do
            case "$line" in
              Id=*)
                remember_unit_state "$unit" "$load" "$active" "$result"
                unit="''${line#Id=}"
                load=""
                active=""
                result=""
                ;;
              LoadState=*) load="''${line#LoadState=}" ;;
              ActiveState=*) active="''${line#ActiveState=}" ;;
              Result=*) result="''${line#Result=}" ;;
            esac
          done < <(sctl show ${lib.escapeShellArgs systemWatched} -p Id,LoadState,ActiveState,Result --no-pager 2>/dev/null || true)
          remember_unit_state "$unit" "$load" "$active" "$result"

          check_timer_elapse() {
            local t="$1" tload="$2" tactive="$3" tsub="$4" tnext="$5"
            [ -n "$t" ] || return 0
            [ "$tload" = "loaded" ] || return 0
            [ "$tsub" != "running" ] || return 0
            case "$tactive" in
              active|waiting)
                case "$tnext" in
                  ""|0|"n/a") REASONS+=("timer-dead:$t") ;;
                esac
                ;;
            esac
          }
          tunit=""
          tload=""
          tactive=""
          tsub=""
          tnext=""
          while IFS= read -r line; do
            case "$line" in
              Id=*)
                check_timer_elapse "$tunit" "$tload" "$tactive" "$tsub" "$tnext"
                tunit="''${line#Id=}"
                tload=""
                tactive=""
                tsub=""
                tnext=""
                ;;
              LoadState=*) tload="''${line#LoadState=}" ;;
              ActiveState=*) tactive="''${line#ActiveState=}" ;;
              SubState=*) tsub="''${line#SubState=}" ;;
              NextElapseUSecRealtime=*) tnext="''${line#NextElapseUSecRealtime=}" ;;
            esac
          done < <(sctl show ${lib.escapeShellArgs (map (u: "${lib.removeSuffix ".service" u}.timer") systemWatched)} -p Id,LoadState,ActiveState,SubState,NextElapseUSecRealtime --no-pager 2>/dev/null || true)
          check_timer_elapse "$tunit" "$tload" "$tactive" "$tsub" "$tnext"
        fi
      ''}
      ${lib.optionalString (userWatched != []) ''
        remember_user_state() {
          local who="$1" unit="$2" load="$3" active="$4" result="$5"
          [ -n "$unit" ] || return 0
          # scope user never probes the system journal: names can share across managers
          UNIT_RESULTS["user@$who:$unit"]="$(watch_unit_verdict "$unit" "$load" "$active" "$result" user)"
        }
        if [ "$UNIT_OBSERVER" = "systemd" ]; then
          ${lib.concatMapStringsSep "\n" (who: ''
            unit=""
            load=""
            active=""
            result=""
            while IFS= read -r line; do
              case "$line" in
                Id=*)
                  remember_user_state "${who}" "$unit" "$load" "$active" "$result"
                  unit="''${line#Id=}"
                  load=""
                  active=""
                  result=""
                  ;;
                LoadState=*) load="''${line#LoadState=}" ;;
                ActiveState=*) active="''${line#ActiveState=}" ;;
                Result=*) result="''${line#Result=}" ;;
              esac
            done < <(sctl --user -M "${who}@.host" show ${lib.escapeShellArgs (map (u: u.unit) (builtins.filter (u: u.user == who) userWatched))} -p Id,LoadState,ActiveState,Result --no-pager 2>/dev/null || true)
            remember_user_state "${who}" "$unit" "$load" "$active" "$result"
          '')
          watchUsers}
        fi
      ''}

      unit_result() {
        local u="$1"
        printf '%s' "''${UNIT_RESULTS[$u]:-unknown}"
      }

      # A unit that has never run reports "success" with no timestamp. Absence
      # is explicit neutral evidence, and so is `unknown`: an entry a rebuild
      # just added, or a user manager that has not started, has no run to judge.
      WATCH_JSON="{}"
      # `-` is a no-op sentinel so an empty watchUnits list cannot emit the
      # invalid shell `for u in ; do`.
      for u in ${lib.escapeShellArgs (watchedUnits ++ ["-"])}; do
        [ "$u" = "-" ] && continue
        r="$(unit_result "$u")"
        # The neutral set lives in the shared rule, so the fixture exercises
        # the shipped decision rather than a copy of it: only a Result systemd
        # recorded can convict a unit, never an entry still waiting for its
        # first answer.
        if unit_result_degrades "$r"; then
          REASONS+=("unit-failed:$u:$r")
        fi
        WATCH_JSON="$(printf '%s' "$WATCH_JSON" | jq -c --arg k "$u" --arg v "$r" '. + {($k): $v}')"
      done

      GEN_EPOCH=0
      if [ -L /nix/var/nix/profiles/system ]; then
        # The SYMLINK's mtime is the switch time. `stat -L` follows into the
        # store closure, whose mtime is the build time (years old on a reused
        # path) — that reported a 497 879 h "stale" generation on 2026-10-19.
        GEN_EPOCH="$(stat -c %Y /nix/var/nix/profiles/system 2>/dev/null || echo 0)"
      fi
      GEN_AGE_H=0
      if [ "$GEN_EPOCH" -gt 0 ]; then
        GEN_AGE_H="$(awk -v now="$(date +%s)" -v then="$GEN_EPOCH" 'BEGIN { printf "%.1f", (now - then) / 3600 }')"
      fi
      if awk -v age="$GEN_AGE_H" -v max="${toString cfg.generationMaxAgeHours}" 'BEGIN { exit !(age > max) }'; then
        REASONS+=("generation-stale:''${GEN_AGE_H}h")
      fi

      disk_pct() {
        local p="$1"
        if [ -e "$p" ]; then
          df -P "$p" 2>/dev/null | awk 'NR==2 { gsub("%", "", $5); print $5 }'
        else
          printf 'null'
        fi
      }
      DISK_JSON="$(jq -n \
        --argjson root "$(disk_pct /)" \
        --argjson nix "$(disk_pct /nix/store)" \
        --argjson data "$(disk_pct /srv/data)" \
        '{root: $root, nix: $nix, data: $data}')"

      for p in / /nix/store /srv/data; do
        v="$(disk_pct "$p")"
        [ "$v" = "null" ] && continue
        if [ "$v" -ge "${toString cfg.degradeOnDiskPct}" ]; then
          REASONS+=("disk-high:$p:$v%")
        fi
      done

      # --- pressure (the metric that actually predicts a wedged NAS) ---------
      psi() {
        local f="/proc/pressure/$1"
        if [ -r "$f" ]; then
          awk '{ for (i=1; i<=NF; i++) if ($i ~ /^avg10=/) { sub("avg10=", "", $i); print $i } }' "$f" | head -1
        else
          printf '0.00'
        fi
      }
      IO_PSI="$(psi io)"
      MEM_PSI="$(psi memory)"
      # Kernels without CONFIG_PSI have no /proc/pressure entry; a missing
      # metric must be 0.00, not an empty --argjson that kills the event.
      [ -n "$IO_PSI" ] || IO_PSI="0.00"
      [ -n "$MEM_PSI" ] || MEM_PSI="0.00"

      # The Steam prefill writes one JSON object per run with the cache bytes it
      # grew and the bytes it pulled from Valve. It is not copied into this
      # ledger: at a 15-minute cadence the fill's numbers would be interleaved
      # with 95 identical readings of them. Newest run is projected instead.
      PREFILL_JSON="null"
      ${lib.optionalString (cfg.prefillRuns != null) ''
        if [ -r "${cfg.prefillRuns}" ]; then
          last="$(tail -n 1 "${cfg.prefillRuns}" 2>/dev/null || true)"
          # A half-written tail must not take the whole event down with it.
          if [ -n "$last" ] && printf '%s' "$last" | jq -e . >/dev/null 2>&1; then
            PREFILL_JSON="$last"
          fi
        fi
      ''}

      # The audit writes one TSV line per run (`ts`, `outcome`, `reason`). Its
      # unit Result is `success` even when every agent tier failed — the script
      # records the failure and exits 0 so the next run still happens — so the
      # outcome file, not the unit state, is the signal. A stale record degrades
      # too: an audit that stopped running reports nothing, and silence is not a
      # verdict.
      AUDIT_JSON="null"
      ${lib.optionalString (cfg.auditRecord != null) ''
        AUDIT_TS=""
        AUDIT_OUTCOME=""
        AUDIT_REASON=""
        if [ -r "${cfg.auditRecord}" ]; then
          IFS=$'\t' read -r AUDIT_TS AUDIT_OUTCOME AUDIT_REASON < "${cfg.auditRecord}" || true
        fi
        if [ -n "$AUDIT_OUTCOME" ]; then
          AUDIT_JSON="$(jq -cn --arg ts "$AUDIT_TS" --arg outcome "$AUDIT_OUTCOME" \
            --arg reason "''${AUDIT_REASON:-}" \
            '{ts: $ts, outcome: $outcome, reason: $reason}')"
          # Assigned, not inlined: a `case` on a literal word trips SC2194, and
          # writeShellApplication fails the build on any shellcheck finding.
          AUDIT_FAIL_SET=" ${lib.concatStringsSep " " cfg.auditFailOutcomes} "
          case "$AUDIT_FAIL_SET" in
            *" $AUDIT_OUTCOME "*) REASONS+=("audit-failed:$AUDIT_OUTCOME") ;;
          esac
          AUDIT_EPOCH="$(date -d "$AUDIT_TS" +%s 2>/dev/null || echo 0)"
          if [ "$AUDIT_EPOCH" -gt 0 ]; then
            AUDIT_AGE_H="$(awk -v now="$(date +%s)" -v then="$AUDIT_EPOCH" 'BEGIN { printf "%.1f", (now - then) / 3600 }')"
            if awk -v age="$AUDIT_AGE_H" -v max="${toString cfg.auditMaxAgeHours}" 'BEGIN { exit !(age > max) }'; then
              REASONS+=("audit-stale:''${AUDIT_AGE_H}h")
            fi
          fi
        fi
      ''}

      PEERS_JSON="{}"
      ${lib.optionalString cfg.ingest.enable ''
        INCOMING="$ROOT/incoming"
        mkdir -p "$INCOMING"
        for f in "$INCOMING"/*.json; do
          [ -e "$f" ] || continue
          peer="$(basename "$f" .json)"
          [ "$peer" != "$HOST" ] || continue
          peer_state="$(jq -r '.state // "unknown"' "$f" 2>/dev/null || true)"
          [ -n "$peer_state" ] || peer_state="unknown"
          PEER_AGE_H="$(awk -v now="$(date +%s)" -v mtime="$(stat -c %Y "$f" 2>/dev/null || echo 0)" \
            'BEGIN { if (mtime > 0) printf "%.1f", (now - mtime) / 3600; else print "0.0" }')"
          PEERS_JSON="$(printf '%s' "$PEERS_JSON" | jq -c --arg k "$peer" --arg s "$peer_state" \
            --argjson a "$PEER_AGE_H" '. + {($k): {state: $s, age_h: $a}}')"
          PEER_MAX="${toString cfg.ingest.peerMaxAgeHours}"
          PEER_MAX_BY_HOST="${PEER_MAX_BY_HOST}"
          PEER_PAD=" $PEER_MAX_BY_HOST "
          case $PEER_PAD in
            *" $peer="*) PEER_MAX="''${PEER_PAD##* "$peer"=}"; PEER_MAX="''${PEER_MAX%% *}" ;;
          esac
          if awk -v age="$PEER_AGE_H" -v max="$PEER_MAX" 'BEGIN { exit !(age > max) }'; then
            REASONS+=("peer-stale:$peer:''${PEER_AGE_H}h")
          elif [ "$peer_state" != "ok" ] && awk -v age="$PEER_AGE_H" -v max="${toString cfg.ingest.peerMaxAgeHours}" 'BEGIN { exit !(age <= max) }'; then
            REASONS+=("peer-degraded:$peer:$peer_state")
          fi
        done
      ''}

      QUEUE_JSON="null"
      ${lib.optionalString (cfg.queueProbe.url != "") ''
        QROW=""
        if QROW="$(curl -fsS --max-time ${toString cfg.queueProbe.timeoutSeconds} "${cfg.queueProbe.url}" 2>/dev/null \
          | jq -c '(if type == "array" then .[0] else . end) // empty' 2>/dev/null)" \
          && [ -n "$QROW" ]; then
          QUEUE_JSON="$(printf '%s' "$QROW" | jq -c '{
            open_person: (.openPerson // .open_person // 0),
            open_action: (.openAction // .open_action // 0),
            unmatched_fresh: (.unmatchedFresh // .unmatched_fresh // 0),
            newest_mail_age_h: (.newestMailAgeH // .newest_mail_age_h // 0),
            prior_week_mails: (.priorWeekMails // .prior_week_mails // 0)
          }')"
          qnum() { printf '%s' "$QUEUE_JSON" | jq -r --arg k "$1" '.[$k] // 0'; }
          Q_PERSON="$(qnum open_person)"
          Q_ACTION="$(qnum open_action)"
          Q_UNMATCHED="$(qnum unmatched_fresh)"
          Q_LAG="$(qnum newest_mail_age_h)"
          Q_PRIOR="$(qnum prior_week_mails)"
          if [ "$Q_PERSON" -gt ${toString cfg.queueProbe.maxOpenPerson} ]; then
            REASONS+=("queue-person:$Q_PERSON")
          fi
          if [ "$Q_ACTION" -gt ${toString cfg.queueProbe.maxOpenAction} ]; then
            REASONS+=("queue-action:$Q_ACTION")
          fi
          if [ "$Q_UNMATCHED" -gt ${toString cfg.queueProbe.maxUnmatchedFresh} ]; then
            REASONS+=("queue-unmatched:$Q_UNMATCHED")
          fi
          if awk -v age="$Q_LAG" -v max="${toString cfg.queueProbe.maxMailAgeHours}" -v base="$Q_PRIOR" \
            'BEGIN { exit !(age > max && base > 0) }'; then
            REASONS+=("mail-stalled:''${Q_LAG}h")
          fi
        else
          REASONS+=("queue-unreachable")
        fi
      ''}

      STATE="$(sentinel_state_from_reasons)"
      HEALTH_TEXT="$STATE"

      REASONS_JSON="$(printf '%s\n' "''${REASONS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
      # `[]` is a claim that a scan ran and found nothing. On a host with no
      # manager the loop above reads an empty list because systemctl cannot
      # answer at all, so publish `null` instead: unknown, not zero. Consumers
      # already treat a missing list as "no names to show" (`// []`), and no
      # reader can mistake `null` for a clean count.
      if [ "$UNIT_OBSERVER" = "systemd" ]; then
        FAILED_JSON="$(printf '%s\n' "''${FAILED_UNITS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
        BAD_JSON="$(printf '%s\n' "''${BAD_UNITS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
      else
        FAILED_JSON="null"
        BAD_JSON="null"
      fi

      NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      EVENT="$(jq -cn \
        --arg ts "$NOW" \
        --arg host "$HOST" \
        --arg state "$STATE" \
        --argjson reasons "$REASONS_JSON" \
        --argjson failed_units "$FAILED_JSON" \
        --argjson bad_setting_units "$BAD_JSON" \
        --argjson jobs "$WATCH_JSON" \
        --argjson gen_age_h "$GEN_AGE_H" \
        --argjson disk "$DISK_JSON" \
        --argjson io_psi "$IO_PSI" \
        --argjson mem_psi "$MEM_PSI" \
        --argjson prefill "$PREFILL_JSON" \
        --argjson audit "$AUDIT_JSON" \
        --argjson peers "$PEERS_JSON" \
        --argjson queue "$QUEUE_JSON" \
        --arg unit_observer "$UNIT_OBSERVER" \
        '{schema: 1, ts: $ts, host: $host, state: $state, reasons: $reasons,
          unit_observer: $unit_observer,
          failed_units: $failed_units, bad_setting_units: $bad_setting_units,
          jobs: $jobs, generation_age_h: $gen_age_h,
          disk_pct: $disk, psi: {io: $io_psi, memory: $mem_psi},
          prefill: $prefill, audit: $audit, peers: $peers, queue: $queue}')"

      printf '%s\n' "$EVENT" >> "$LEDGER"
      # Bounded history: ~100 days at the 15-minute default, enough to correlate
      # with a weekly audit without letting a timer fill the root filesystem.
      tail -n ${toString cfg.ledgerMaxLines} "$LEDGER" > "$LEDGER.tmp" && mv "$LEDGER.tmp" "$LEDGER"

      printf '%s\n' "$EVENT" | jq . > "$STATUS"
      printf '%s\n' "$HEALTH_TEXT" > "$HEALTH"

      ${lib.optionalString (cfg.push.url != "") ''
        if [ ! -r "$PUSH_TOKEN_FILE" ]; then
          echo "push: no readable token file; nothing sent"
        else
          PUSH_TOKEN="$(cat "$PUSH_TOKEN_FILE")"
          PUSH_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 \
            -H "Authorization: Bearer $PUSH_TOKEN" \
            -H 'Content-Type: application/json' \
            --data "$EVENT" "$PUSH_URL" || true)"
          case "$PUSH_CODE" in
            2??) ;;
            *) echo "push: $PUSH_URL answered ''${PUSH_CODE:-nothing}" ;;
          esac
        fi
      ''}

      ${lib.optionalString (cfg.notify.url != "") ''
        # The publisher is the one the appflow triage already proves: same URL,
        # topic, user and password file, so a second ntfy configuration never
        # exists on this fleet. A push every 15 minutes teaches a person to
        # ignore the topic, so the state plus reasons are hashed and only a
        # change is sent - a recovery is a change too. A failed push must not
        # fail collection: the ledger and the health endpoint are the durable
        # record, and the next run retries because the signature only advances
        # on a 200.
        SIG="$(printf '%s\n' "$STATE" "$REASONS_JSON" | sha256sum | cut -c1-16)"
        LAST=""
        if [ -r "$ROOT/notify.sig" ]; then
          LAST="$(cat "$ROOT/notify.sig")"
        fi
        if [ "$SIG" != "$LAST" ]; then
          if [ -z "$LAST" ] && [ "$STATE" = "ok" ]; then
            printf '%s' "$SIG" > "$ROOT/notify.sig"
          else
            if [ "$STATE" = "ok" ]; then
              TITLE="fleet-sentinel: $HOST recovered"
              TAGS="white_check_mark"
            else
              TITLE="fleet-sentinel: $HOST degraded"
              TAGS="warning"
            fi
            BODY="$(printf '%s' "$REASONS_JSON" | jq -r 'if length == 0 then "ok" else join(", ") end')"
            if [ "$STATE" != "ok" ]; then
              UNITS="$(jq -r '(.failed_units // []) | join(", ")' "$ROOT/www/status.json" 2>/dev/null || true)"
              if [ -n "$UNITS" ]; then
                BODY="$BODY - $UNITS"
              fi
            fi
            AUTH=()
            if [ -n "''${NOTIFY_USER:-}" ] && [ -n "''${NOTIFY_PASSWORD_FILE:-}" ] && [ -r "''${NOTIFY_PASSWORD_FILE:-/nonexistent}" ]; then
              AUTH=(-u "$NOTIFY_USER:$(cat "$NOTIFY_PASSWORD_FILE")")
            fi
            CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "''${AUTH[@]}" -H "Title: $TITLE" -H "Tags: $TAGS" --data "$BODY" "$NOTIFY_URL/$NOTIFY_TOPIC" || true)"
            if [ "$CODE" = "200" ]; then
              printf '%s' "$SIG" > "$ROOT/notify.sig"
            else
              echo "notify: $NOTIFY_TOPIC answered $CODE"
            fi
          fi
        fi
      ''}

      # --- dashboard (static; reads status.json client-side) -----------------
      # The markup is a file (modules/services/fleet-sentinel-dashboard.html):
      # HTML/CSS/JS is content, not configuration, and in a Nix string every JS
      # template hole had to be double-escaped — a trap for the next editor.
      install -Dm644 ${./fleet-sentinel-dashboard.html} "$WWW/index.html"
    '';
  };
in {
  options.services.fleetSentinel = {
    enable = lib.mkEnableOption "append-only fleet observation ledger and health endpoint";

    stateDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/fleet-sentinel";
      description = "Ledger, status and static dashboard directory.";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "15min";
      description = "Collection interval (systemd time span).";
    };

    ledgerMaxLines = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10000;
      description = "Rotate the JSONL ledger to this many lines.";
    };

    ioSchedulingClass = lib.mkOption {
      type = lib.types.enum ["realtime" "best-effort" "idle"];
      default = "best-effort";
      description = "IO scheduling class of the collector; idle yields the spindle to NAS load, best-effort keeps the witness timely.";
    };

    generationMaxAgeHours = lib.mkOption {
      type = lib.types.float;
      default = 72.0;
      description = ''
        Degrade when the running system generation is older than this. 72 h is
        three missed 04:00 autoUpgrade windows on frieren — late enough not to
        fire on a quiet weekend, early enough to catch a broken update path.
      '';
    };

    ignoreFailedUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["mnt-burgernas-peachcable.mount"];
      description = ''
        Units whose failed state is expected — a dependency that is off by design,
        not a fault — and must not degrade the sentinel.
      '';
    };

    degradeOnDiskPct = lib.mkOption {
      type = lib.types.ints.between 50 99;
      default = 90;
      description = "Degrade when any watched filesystem is at or above this percentage.";
    };

    prefillRuns = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        JSONL file a self-measuring job appends to, one object per run; the
        newest object is projected into `status.json` as `prefill`. Null means
        no such job on this host. Point it at
        {option}`services.steamCache.prefill.ledger` on a host that prefills.
      '';
    };

    auditRecord = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        File a scheduled audit rewrites after each run, one tab-separated line:
        ISO timestamp, outcome, reason. Its newest contents are projected into
        `status.json` as `audit`; an outcome listed in
        {option}`auditFailOutcomes` degrades the sentinel, and so does a record
        older than {option}`auditMaxAgeHours`. Null means no such job on this
        host. The path must be readable by the collector (root), so it cannot
        live under a user's home — the collector runs with `ProtectHome`.
      '';
    };

    auditFailOutcomes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["fallback"];
      description = ''
        Outcomes that degrade the sentinel when they are the newest record. The
        producer decides the vocabulary, and only an outcome that means the job
        ran and did not do its work belongs here: `fallback` is a cascade that
        tried every tier and failed. `skipped` is deliberately not a default —
        a job with no input has not run, so its record is a report rather than a
        failure, and the same rule keeps a unit a rebuild just added from
        paging before its first run. A host that wants a skip to page lists it
        here by name.
      '';
    };

    auditMaxAgeHours = lib.mkOption {
      type = lib.types.float;
      default = 192.0;
      description = ''
        Degrade when the newest audit record is older than this. 192 h is a
        weekly cadence plus a missed week, so one skipped run is reported rather
        than waited out.
      '';
    };

    queueProbe = {
      url = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          HTTP endpoint answering one JSON object of mail-queue counts:
          `open_person`, `open_action`, `unmatched_fresh`,
          `newest_mail_age_h`, `prior_week_mails` — the archive's own
          `/api/queue-health`. Keys are read in the API's camelCase as well as
          snake_case, because NpgsqlRest camelCases every column it projects.
          Empty records `queue: null` and never degrades,
          so a host without a mail queue needs no configuration. A watched unit
          that exited 0 says the timer fired; these counts are what says the
          queue moved, so "the queue stopped draining" arrives as a page rather
          than as silence.
        '';
      };

      timeoutSeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 5;
        description = "Seconds the probe may take before it counts as unreachable.";
      };

      maxOpenPerson = lib.mkOption {
        type = lib.types.ints.positive;
        default = 25;
        description = ''
          Degrade above this many unresolved person-tier messages. A backlog
          threshold, not a rate: a queue nobody works is the fault this catches,
          and it clears only when somebody works it.
        '';
      };

      maxOpenAction = lib.mkOption {
        type = lib.types.ints.positive;
        default = 40;
        description = "Degrade above this many unresolved action-tier messages.";
      };

      maxUnmatchedFresh = lib.mkOption {
        type = lib.types.ints.positive;
        default = 20;
        description = ''
          Degrade above this many `review` messages younger than 48 h — mail no
          rule claimed and no engine could place, which is what the router
          stopping looks like. Person and action rows are owned by `human`
          whether or not a rule matched them, so they say how busy the queue is
          and the review tier is the one that says the router stopped. Digest
          and robot traffic is excluded: a mailbox of receipts is not a broken
          router.
        '';
      };

      maxMailAgeHours = lib.mkOption {
        type = lib.types.float;
        default = 26.0;
        description = ''
          Degrade when the newest archived message is older than this and the
          mailbox had mail in the previous week. The age alone cannot tell a
          quiet mailbox from a stalled importer; the prior week's volume can.
        '';
      };
    };

    watchUnits = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          unit = lib.mkOption {
            type = lib.types.str;
            description = "Oneshot/timer service whose `Result` property is recorded.";
          };
          user = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Account whose user manager holds the unit; null asks the system
              manager. A watched user unit is recorded as
              `user@<account>:<unit>`, the form
              {option}`ignoreFailedUnits` already matches.
              The system manager answers not-found for `~/.config/systemd/user`,
              and recording that as `absent` would claim neutral evidence about
              a unit nothing ever asked about, so the entry is asked of
              `<account>@.host` the way {option}`collectUserUnits` already
              queries. One query per account, and a manager that is not running
              answers nothing: those units read `unknown`, which `jobs` names
              without claiming a failure systemd never recorded.
            '';
          };
          reason = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Why this unit is watched (documentation only).";
          };
        };
      });
      default = [];
      description = ''
        Jobs whose last result should degrade the sentinel when not `success`.
        `absent` is recorded only when systemd positively answers not-found and
        is neutral because the host proved the unit is not installed. `unknown`
        is neutral for the same reason: it is what any entry reads until the
        observer has answered for it once, so a unit a rebuild adds is never
        convicted before its first run. Only a Result systemd recorded as
        something other than `success` degrades. A host with no systemd manager
        records `unobservable` as `unit-status-unobservable`.
      '';
    };

    collectUserUnits = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also count failed units from each logged-in user's systemd manager.
        Off by default because it changes what a host's verdict means: a user
        unit that fails by design would degrade the host, and that is a decision
        for the host that owns it, not a side effect of enabling the sentinel.
        The names are qualified `user@<account>:<unit>`, and an entry in
        {option}`ignoreFailedUnits` matches either the bare unit or that form.
      '';
    };

    notify = {
      url = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          Push server base URL. Empty sends nothing, so a host without a push
          server needs no configuration. Point this at the same server and
          credential the appflow triage uses rather than adding a second one.
        '';
      };
      topic = lib.mkOption {
        type = lib.types.str;
        default = "fleet";
        description = "Topic a state change is published to.";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "User for HTTP basic auth; empty sends no credentials.";
      };
      passwordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          File holding that user's password. A path, never an inline secret, so
          the collector can read a sops-managed file without it landing in the
          Nix store.
        '';
      };
    };

    push = {
      url = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          Central collector URL this host POSTs its status event to. Empty
          means the host is observed only by its own ledger. The receiver is a
          UNIX-socket service behind the collector's existing vhost, so no port
          is opened for it — point this at that vhost's `/sentinel/ingest`.
        '';
      };
      tokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          File holding the bearer the receiver checks. A path, never an inline
          secret, so a sops-rendered file is used and nothing lands in the Nix
          store. Required whenever {option}`push.url` is set.
        '';
      };
    };

    ingest = {
      enable = lib.mkEnableOption "the UNIX-socket endpoint peers push their status to";

      socket = lib.mkOption {
        type = lib.types.path;
        default = "/run/fleet-sentinel/ingest.sock";
        description = ''
          Socket the receiver listens on. The vhost proxies to it, which is how
          this adds no listening port to the host.
        '';
      };

      tokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          File holding the bearer a push must present. Required when
          {option}`ingest.enable` is set: a receiver without one refuses every
          push, which is the only safe default for a write endpoint.
        '';
      };

      socketGroup = lib.mkOption {
        type = lib.types.str;
        default = "nginx";
        description = "Group allowed to connect to {option}`ingest.socket`.";
      };

      peerMaxAgeHours = lib.mkOption {
        type = lib.types.float;
        default = 1.0;
        description = ''
          Degrade when a peer's newest push is older than this. One hour is
          four missed collections at the 15-minute default: long enough not to
          fire on a slow run, short enough to report a dead collector the same
          morning rather than never.
        '';
      };

      peerMaxAgeHoursByHost = lib.mkOption {
        type = lib.types.attrsOf lib.types.float;
        default = {};
        example = {stark = 48.0;};
        description = ''
          Per-peer staleness budget, overriding peerMaxAgeHours for that peer.
          A host that powers off by design — a gaming kiosk sleeps most of the
          day — is silent for hours without anything being wrong, and the
          one-hour default degraded the hub every evening (stark, 2026-12-06).
          The budget is the expectation: inside it the silence reads as the
          host's shape, past it the collector is dead or the host is gone,
          which is exactly the signal the hub exists for. Peers absent here
          keep the default — an always-on host has no such excuse.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.push.url == "" || cfg.push.tokenFile != null;
        message = "services.fleetSentinel.push.url is set without push.tokenFile; the receiver would refuse every unauthenticated push.";
      }
      {
        assertion = !cfg.ingest.enable || cfg.ingest.tokenFile != null;
        message = "services.fleetSentinel.ingest.enable is set without ingest.tokenFile; a write endpoint must refuse rather than accept everything.";
      }
    ];

    systemd.tmpfiles.rules =
      [
        "d ${cfg.stateDir} 0755 root root -"
        "d ${cfg.stateDir}/www 0755 root root -"
      ]
      ++ lib.optionals cfg.ingest.enable ["d ${cfg.stateDir}/incoming 0755 root root -"];

    systemd.services.fleet-sentinel = {
      description = "Fleet sentinel: collect observation ledger + health";
      wants = ["network-online.target"];
      after = ["network-online.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${collect}/bin/fleet-sentinel-collect";
        Environment =
          lib.optionals (cfg.notify.url != "") [
            "NOTIFY_URL=${cfg.notify.url}"
            "NOTIFY_TOPIC=${cfg.notify.topic}"
            "NOTIFY_USER=${cfg.notify.user}"
          ]
          ++ lib.optional (cfg.notify.passwordFile != null)
          "NOTIFY_PASSWORD_FILE=${toString cfg.notify.passwordFile}"
          ++ lib.optionals (cfg.push.url != "") ["PUSH_URL=${pushUrlEffective}"]
          ++ lib.optional (cfg.push.tokenFile != null)
          "PUSH_TOKEN_FILE=${toString cfg.push.tokenFile}";
        TimeoutStartSec = 840;
        Nice = 10;
        IOSchedulingClass = cfg.ioSchedulingClass;
        # Read-only view of the system; the only write is its own state dir.
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [cfg.stateDir];
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };

    systemd.timers.fleet-sentinel = {
      description = "Collect fleet sentinel observations";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "3min";
        OnUnitActiveSec = cfg.interval;
        Persistent = true;
        RandomizedDelaySec = "45s";
      };
    };

    systemd.services.fleet-sentinel-ingest = lib.mkIf cfg.ingest.enable {
      description = "Fleet sentinel ingest: peers push their status here";
      wantedBy = ["multi-user.target"];
      after = ["network.target"];
      unitConfig.X-Fleet-Role = "daemon";
      serviceConfig = {
        Type = "simple";
        ExecStart = "${ingestPackage}/bin/fleet-sentinel-ingest -socket ${cfg.ingest.socket} -incoming ${cfg.stateDir}/incoming -token-file ${toString cfg.ingest.tokenFile} -socket-group ${cfg.ingest.socketGroup}";
        Restart = "on-failure";
        RestartSec = 3;
        RuntimeDirectory = "fleet-sentinel";
        RuntimeDirectoryMode = "0755";
        ReadWritePaths = [cfg.stateDir];
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}

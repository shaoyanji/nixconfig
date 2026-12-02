#!/usr/bin/env bash
# oom-guard.sh — run a command on a memory-tight host without taking the machine
# down with it.
#
# WHY THIS EXISTS (measured on frieren, 2026-10-15)
#   `nix flake check` on this 11 GiB NAS evaluates EVERY flake output, not just
#   `checks` — the tail of its own output is "checking flake output
#   'nixosConfigurations' ... checking NixOS configuration
#   'nixosConfigurations.<host>'". 23 NixOS configurations at ~198 MiB of
#   evaluator heap each is ~4.5 GiB, which is what actually happened: 339.78 s
#   wall clock, 6078.5 MiB peak RSS, SIGKILL (exit 137), and the host left at
#   62 % sustained IO-stall (PSI) with 5.4 GiB of swap in use.
#
#   A crashed agent cannot repair the host it crashed, so cleanup of flake/checks.nix
#   is NOT sufficient: the fleet rule is that every evaluation is bounded AND
#   watched. This wrapper does both.
#
#   It does NOT replace the one-host-per-process rule. Peak memory is still
#   O(number of hosts forced by the command), so pass one host at a time.
#
# WATCHDOG (checked every --interval seconds, default 10)
#   * /proc/vmstat oom_kill increases            -> abort, someone was killed
#   * memory PSI full avg10  > MEM_PRESSURE      -> abort, tasks stalling on reclaim
#   * io     PSI full avg10  > IO_PRESSURE       -> abort, storage is the bottleneck
#   * MemAvailable          < MIN_AVAIL_MB       -> abort, but ONLY when the drop from
#     this run's own baseline exceeds AVAIL_MARGIN_MB. The absolute floor alone false-
#     fires on any host whose ambient level already sits below it: lumi (960 MiB +
#     3 GiB zram) idles at ~280 MiB available BY DESIGN, its eval fits in the zram
#     cushion (measured 2026-11-29: dip to 36 MiB, ~240 MiB swapped, rc 0, no PSI
#     catastrophe), and the unadjusted floor aborted every guarded command 1 s in —
#     the pre-existing-state bug the PSI thresholds already solve below. Marginal
#     consumption is what a watchdog can fairly blame on the command; reclaim stalls
#     remain PSI's job either way.
#   /proc/vmstat is read directly rather than grepping the journal: it is an
#   exact counter and costs no I/O on a host whose journal is already busy.
#
# PRE-EXISTING PRESSURE IS MEASURED, NOT TAKEN AS OURS. The two PSI thresholds are
# absolute, so on a host whose spindle is ALREADY saturated by something else
# (frieren ran at io full avg10 44-61 % from unrelated work on 2026-10-20) every
# guarded command aborted 1-10 s in — a 1.1 s `nix build --dry-run` was killed at
# 61 % ambient, and the gate simply could not be run. The effective limits are
# therefore `max(THRESHOLD, baseline + PRESSURE_MARGIN)`: pressure this run did not
# create cannot be fixed by killing it, while a run that pushes pressure further up
# still aborts. Baselines are printed with the result, so the number is never read
# as "the command caused this".
#
# USAGE
#   oom-guard.sh [--timeout SECONDS] [--interval SECONDS] [--label TEXT] -- CMD...
#
#   --timeout   wall-clock bound for CMD (default 120; a single host evaluation
#               needs headroom, a leaf `nix eval` does not — pass 3 for those)
#
# EXIT CODES
#   0   command succeeded
#   1   command failed
#   2   watchdog aborted (reason printed; command killed)
#   124 command exceeded --timeout
set -uo pipefail

TIMEOUT=120
INTERVAL=10
LABEL="cmd"
# Pre-flight quiet window: wait, boundedly, for the ambient pressure this command
# did not create to leave room for the run. 0 keeps the old behaviour.
QUIET_WAIT=${QUIET_WAIT:-0}
QUIET_INTERVAL=${QUIET_INTERVAL:-5}
QUIET_HEADROOM=${QUIET_HEADROOM:-20}
# Overridable so the wait itself can be proved without a loaded host.
PRESSURE_DIR=${PRESSURE_DIR:-/proc/pressure}
MEM_PRESSURE=${MEM_PRESSURE:-40}
IO_PRESSURE=${IO_PRESSURE:-60}
MIN_AVAIL_MB=${MIN_AVAIL_MB:-400}
AVAIL_MARGIN_MB=${AVAIL_MARGIN_MB:-384}
PRESSURE_MARGIN=${PRESSURE_MARGIN:-5}

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --interval) INTERVAL="$2"; shift 2 ;;
    --label) LABEL="$2"; shift 2 ;;
    --wait) QUIET_WAIT="$2"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { echo "oom-guard: no command given" >&2; exit 1; }

psifull() { # file, want "avg10" of the `full` line
  awk '$1=="full" {for (i=1;i<=NF;i++) if ($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$1" 2>/dev/null
}
avail_mb() { awk '/^MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null; }
oom_events() { awk '/^oom_kill/{print $2}' /proc/vmstat 2>/dev/null; }

# A run that starts on a host already saturated is the case that cannot be
# fixed by killing it: frieren's spindle sits at io full avg10 44-71 % from
# unrelated store-wide work for hours (2026-11-02: a 68-minute
# nix-collect-garbage scan and an image-daily publish writing 130 MiB while the
# gate was retried six times). The gate's own build leg adds ~26 points over
# 220 s, so started at 45 % ambient it crossed the 60 % ceiling and was killed
# every time. Wait for ROOM first, bounded by QUIET_WAIT; if it never opens,
# start anyway and say so — this waits, it never lowers a threshold.
if [ "$QUIET_WAIT" -gt 0 ]; then
  quiet_mem=$(awk -v t="$MEM_PRESSURE" -v h="$QUIET_HEADROOM" 'BEGIN{printf "%g", t-h}')
  quiet_io=$(awk -v t="$IO_PRESSURE" -v h="$QUIET_HEADROOM" 'BEGIN{printf "%g", t-h}')
  waited=0
  while :; do
    q_mem=$(psifull "$PRESSURE_DIR/memory"); q_mem=${q_mem:-0}
    q_io=$(psifull "$PRESSURE_DIR/io"); q_io=${q_io:-0}
    if awk -v a="$q_mem" -v b="$quiet_mem" 'BEGIN{exit !(a<=b)}' \
      && awk -v a="$q_io" -v b="$quiet_io" 'BEGIN{exit !(a<=b)}'; then
      echo "oom-guard: quiet window after ${waited}s (mem ${q_mem}%, io ${q_io}%; need <= ${quiet_mem}%/${quiet_io}%)"
      break
    fi
    if [ "$waited" -ge "$QUIET_WAIT" ]; then
      echo "oom-guard: no quiet window after ${waited}s (mem ${q_mem}%, io ${q_io}%; need <= ${quiet_mem}%/${quiet_io}%) — starting anyway" >&2
      break
    fi
    sleep "$QUIET_INTERVAL"
    waited=$((waited + QUIET_INTERVAL))
  done
fi

before_oom=$(oom_events); before_oom=${before_oom:-0}

# Baseline of the pressure this command INHERITS. Sampled before it starts, so the
# limits below can distinguish "the host was already like this" from "the command
# is driving it up".
base_mem=$(psifull "$PRESSURE_DIR/memory"); base_mem=${base_mem:-0}
base_io=$(psifull "$PRESSURE_DIR/io"); base_io=${base_io:-0}
base_avail=$(avail_mb); base_avail=${base_avail:-9999}
mem_limit=$(awk -v t="$MEM_PRESSURE" -v b="$base_mem" -v m="$PRESSURE_MARGIN" 'BEGIN{l=b+m; if (l<t) l=t; printf "%g", l}')
io_limit=$(awk -v t="$IO_PRESSURE" -v b="$base_io" -v m="$PRESSURE_MARGIN" 'BEGIN{l=b+m; if (l<t) l=t; printf "%g", l}')

# Monitor mode puts the job in its OWN process group (pgid == $!), which is what
# makes the measurement honest: `timeout` is the direct child and its own VmHWM is
# ~5 MiB, while the evaluator that actually eats 6 GiB is a grandchild. Sampling
# only $! reported a 4.9 MiB peak for a run that took the host down. With a
# process group we sample every member, and kill the whole group on abort.
set -m
start_ns=$(date +%s%N)
timeout --signal=TERM --kill-after=5 "${TIMEOUT}s" "$@" &
pid=$!
pgid=$pid

peak=0
abort_reason=""
pending_reason=""
last_check=0

# Peak of the tree: sum of per-process high-water marks over every member of the
# group, maxed over samples. Summing HWM counts shared pages once per process, so
# this is an upper bound rather than an exact figure — for a "is this bounded?"
# gate an over-estimate is the safe direction.
tree_peak_kb() {
  ps -eo pid=,pgid= 2>/dev/null | awk -v g="$pgid" '$2==g{print $1}' |
    while read -r p; do awk '/VmHWM/{print $2}' "/proc/$p/status" 2>/dev/null; done |
    awk '{s+=$1} END{print s+0}'
}

while kill -0 "$pid" 2>/dev/null; do
  v=$(tree_peak_kb)
  if [ -n "${v:-}" ] && [ "$v" -gt "$peak" ]; then peak="$v"; fi

  now=$(date +%s)
  if [ $((now - last_check)) -ge "$INTERVAL" ]; then
    last_check=$now
    now_oom=$(oom_events); now_oom=${now_oom:-0}
    mfull=$(psifull "$PRESSURE_DIR/memory"); mfull=${mfull:-0}
    iofull=$(psifull "$PRESSURE_DIR/io"); iofull=${iofull:-0}
    avail=$(avail_mb); avail=${avail:-9999}

    # A PRESSURE SAMPLE IS NOT A VERDICT. The 2026-12-02 sweep aborted at
    # io 65.08/60.00 (baseline 45.48), 64.69/60.00 (49.95), 60.71/60.19 (55.19)
    # and 61.84/60.00 (45.16) — every one within 5 points of its limit, and the
    # next quiet poll after each read io 9.83 %. PSI avg10 is a 10 s window over a
    # host whose spindle work starts and stops in seconds, so one sample above the
    # limit is often the tail of somebody else's write, not this command's own
    # pressure. A PSI breach must therefore hold for the NEXT sample before the
    # kill: it stays a kill for a sustained runaway, and a graze gets to answer
    # itself. oom_kill and the MemAvailable drop stay immediate — memory that is
    # already gone cannot be waited back.
    if [ "$now_oom" -gt "$before_oom" ]; then
      abort_reason="OOM killer fired (/proc/vmstat oom_kill ${before_oom} -> ${now_oom})"
    elif [ "$avail" -lt "$MIN_AVAIL_MB" ] && [ $((base_avail - avail)) -gt "$AVAIL_MARGIN_MB" ]; then
      abort_reason="MemAvailable ${avail} MiB < ${MIN_AVAIL_MB} MiB after a $((base_avail - avail)) MiB drop from baseline ${base_avail} MiB (budget ${AVAIL_MARGIN_MB} MiB)"
    else
      graze=""
      awk -v a="$mfull" -v b="$mem_limit" 'BEGIN{exit !(a>b)}' &&
        graze="memory pressure full avg10=${mfull}% > ${mem_limit}% (baseline ${base_mem}%)"
      [ -n "$graze" ] || {
        awk -v a="$iofull" -v b="$io_limit" 'BEGIN{exit !(a>b)}' &&
          graze="io pressure full avg10=${iofull}% > ${io_limit}% (baseline ${base_io}%)"
      }
      if [ -z "$graze" ]; then
        [ -z "$pending_reason" ] ||
          echo "oom-guard: pressure cleared before the kill (${pending_reason})" >&2
        pending_reason=""
      elif [ "$graze" = "$pending_reason" ]; then
        abort_reason="$graze — held for a full sample"
      else
        pending_reason="$graze"
        echo "oom-guard: pressure grazed the limit; confirming at the next sample (${graze})" >&2
      fi
    fi

    if [ -n "$abort_reason" ]; then
      # Negative pid = the whole process group, so the evaluator grandchild goes too.
      kill -TERM -- -"$pgid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
      sleep 1
      kill -KILL -- -"$pgid" 2>/dev/null || true
      break
    fi
  fi
  sleep 0.2
done

wait "$pid"; rc=$?
end_ns=$(date +%s%N)

awk -v l="$LABEL" -v s="$start_ns" -v e="$end_ns" -v p="$peak" -v rc="$rc" \
  -v bm="$base_mem" -v bi="$base_io" \
  'BEGIN{printf "%-46s %6.2fs  peak %7.1f MiB  rc=%d  baseline mem=%g%% io=%g%%\n", l, (e-s)/1e9, p/1024, rc, bm, bi}'

if [ -n "$abort_reason" ]; then
  echo "ABORTED ($LABEL): ${abort_reason}" >&2
  echo "Host protected; the command did not finish. Reduce its scope (one host at a time)" >&2
  exit 2
fi
exit "$rc"

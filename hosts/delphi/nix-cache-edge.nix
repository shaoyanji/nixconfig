# The tooling side of the fleet's public cache. The Worker source is not rendered
# here: it is a project in the repo, deployed from this host with `task
# dev:nixcache:deploy`. docs/nix-cache-edge.md.
{
  config,
  pkgs,
  cachePkgs,
  systemdJobs,
  ...
}: let
  # The credentials this job needs — Cloudflare R2 keys and the cache signing key
  # — are decrypted with the *user's* age key, so the timer is a user unit. A root
  # unit would need a second sops plane for the same two secrets.
  repo = "${config.users.users.devji.home}/Documents/nixconfig";
  task = "${pkgs.go-task}/bin/task -t ${repo}/Taskfile.yml";

  # A failed run records itself to disk, not the journal [[flake/policies.nix#nix-comments-are-pointers]].
  recordDir = "${config.users.users.devji.home}/.local/state/nixcache-sync";
  syncRun = pkgs.writeShellScript "nixcache-sync-run" ''
    set -uo pipefail
    log=${recordDir}/last-run.log
    mkdir -p ${recordDir}
    : > "$log"
    # `tee`: the journal keeps streaming while the copy survives a vacuum.
    { ${task} dev:nixcache:gc -- --delete && ${task} dev:nixcache:sync -- --hosts delphi,minyx ; } 2>&1 \
      | ${pkgs.coreutils}/bin/tee "$log"
  '';
  syncRecord = pkgs.writeShellScript "nixcache-sync-record" ''
    set -uo pipefail
    mkdir -p ${recordDir}
    log=${recordDir}/last-run.log
    ledger=${recordDir}/runs.jsonl
    [ -f "$log" ] || : > "$log"
    # SERVICE_RESULT/EXIT_CODE/EXIT_STATUS are ExecStopPost-only, so a timeout records as itself.
    # The jq program below is single-quoted on purpose.
    # shellcheck disable=SC2016
    ${pkgs.jq}/bin/jq -cn \
      --arg ts "$(${pkgs.coreutils}/bin/date -u +%FT%TZ)" \
      --arg result "''${SERVICE_RESULT:-unknown}" \
      --arg code "''${EXIT_CODE:-}" \
      --arg status "''${EXIT_STATUS:-}" \
      --arg why "$(${pkgs.coreutils}/bin/tail -n 8 "$log" | ${pkgs.coreutils}/bin/tr '\n' ' ' | ${pkgs.coreutils}/bin/cut -c1-400)" \
      '{ts: $ts, result: $result, exit_code: $code, exit_status: $status, why: $why}' >> "$ledger"
    ${pkgs.coreutils}/bin/tail -n 50 "$ledger" > "$ledger.tmp" && mv "$ledger.tmp" "$ledger"
    ${pkgs.coreutils}/bin/tail -c 131072 "$log" > "$log.tmp" && mv "$log.tmp" "$log"
  '';
  nixcacheSyncJob = systemdJobs.mkTimerJob {} {
    description = "Monthly: collect the edge cache, then substitute and push the aarch64 delta";
    after = ["network-online.target"];
    wants = ["network-online.target"];
    # A cache pull that also uploads needs more than the default 90 s stop timeout.
    serviceConfig = {
      Type = "oneshot";
      WorkingDirectory = repo;
      TimeoutStartSec = "3h";
      ExecStart = "${pkgs.bash}/bin/bash -lc 'exec ${syncRun}'";
      ExecStopPost = "${syncRecord}";
      Restart = "on-failure";
      RestartSec = "2h";
    };
    unitConfig = {
      StartLimitIntervalSec = "12h";
      StartLimitBurst = 3;
    };
    timerDescription = "Monthly edge-cache sync (delphi + minyx)";
    onCalendar = "monthly";
    randomizedDelaySec = "1h";
  };
in {
  # node runs the worker's tests directly (it strips types, so there is no build
  # step and no npm tree); wrangler bundles and deploys; rclone measures the R2
  # bucket against its budget.
  # flake/module-sets.nix cachePkgs pin — the branch tip's nodejs compiled 5h here.
  environment.systemPackages = [
    cachePkgs.nodejs
    cachePkgs.wrangler
    pkgs.rclone
  ];

  # The monthly handoff, and the reason it lives on delphi: this host already owns
  # the edge (deploy, key, budget) and its own gc. Compilation stays in GitHub's
  # aarch64 CI; delphi substitutes the warmed closure and copies only the delta
  # into the bucket. x86_64 is deliberately NOT in this list: there is no
  # /etc/nix/machines here, so `sync` would skip it anyway. Collect first,
  # because a refused push is the budget gate doing its job and the collection
  # is what makes room.
  systemd.user.services.nixcache-sync = nixcacheSyncJob.service;

  # `monthly` is the first of the month; the random delay spreads it off the exact
  # hour when every other timer in the fleet fires.
  systemd.user.timers.nixcache-sync = nixcacheSyncJob.timer;
}

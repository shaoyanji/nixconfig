# fleet-classification-gate — nightly drift sweep: one generated unit per host.
# --max-jobs 1 serialises builds, not evaluation, so one unit per host bounds memory.
{
  config,
  lib,
  pkgs,
  systemdJobs,
  ...
}: let
  cfg = config.services.fleetClassificationGate;

  system = pkgs.stdenv.hostPlatform.system;

  # Membership is the compiled inventory, not a list: a host added to inventory.toml
  # is gated the next night, and a host that leaves stops being gated.
  active =
    lib.filterAttrs
    (_: host: host.status == "active" && host.kind != "external")
    config.fleet.inventory.hosts;

  # Sorted so the `After=` chain is deterministic: a generation must not reorder
  # the schedule (or the store paths) because attrNames happened to differ.
  hosts = lib.sort builtins.lessThan (builtins.attrNames active);

  unitOf = host: "fleet-classification-check-${host}.service";

  # Each check is `After=` the previous host's check, so the timer cannot start
  # twelve evaluators at once. Deliberately NOT `Requires=`: one broken host must
  # not hide the rest — the old shell sweep's `--keep-going` behaviour, expressed as
  # ordering instead of as a flag.
  previous = host: let
    i = lib.lists.findFirstIndex (h: h == host) 0 hosts;
  in
    lib.optional (i > 0) (unitOf (lib.lists.elemAt hosts (i - 1)));

  gateJob = systemdJobs.mkTimerJob {} {
    description = "Nightly systemd classification drift gate (verdict)";
    wants = ["fleet-classification-prewarm.service"] ++ map unitOf hosts;
    after = ["fleet-classification-prewarm.service"] ++ map unitOf hosts;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "fleet-classification-verdict" ''
        set -uo pipefail
        prewarm_status="$(${pkgs.systemd}/bin/systemctl show -p ExecMainStatus --value fleet-classification-prewarm.service 2>/dev/null || true)"
        if [ "$prewarm_status" != "0" ]; then
          echo "classification gate: shared flake-input prewarm did not complete — journalctl -u fleet-classification-prewarm" >&2
          exit 1
        fi
        failed_hosts=""
        for h in ${lib.concatStringsSep " " hosts}; do
          if ${pkgs.systemd}/bin/systemctl is-failed --quiet "fleet-classification-check-$h.service"; then
            failed_hosts="$failed_hosts $h"
          fi
        done
        if [ -n "$failed_hosts" ]; then
          echo "classification gate: failed host(s):$failed_hosts — journalctl -u fleet-classification-check-<host>" >&2
          exit 1
        fi
        echo "${toString (builtins.length hosts)} active host(s): module system + assertions pass"
      ''}";
    };
    onCalendar = cfg.schedule;
    randomizedDelaySec = "10min";
  };
in {
  options.services.fleetClassificationGate = {
    enable = lib.mkEnableOption "the nightly systemd classification drift sweep";

    flakeRef = lib.mkOption {
      type = lib.types.str;
      default = "github:shaoyanji/nixconfig";
      description = ''
        Revision to gate. Defaults to the ref system.autoUpgrade deploys, so drift
        is reported before that revision is installed — not after.
      '';
    };

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 01:00:00";
      description = ''
        OnCalendar expression. Before the 03:00-05:30 nightly window and before the
        04:00 autoUpgrade, so a failure is in the sentinel ledger hours before the
        deploy it warns about.
      '';
    };

    timeout = lib.mkOption {
      type = lib.types.int;
      default = 600;
      description = "Per-host TimeoutStartSec, seconds.";
    };

    prewarmTimeout = lib.mkOption {
      type = lib.types.int;
      default = 1800;
      description = "TimeoutStartSec for the shared recursive flake-input prefetch.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services =
      lib.mapAttrs' (host: hostCfg:
        lib.nameValuePair "fleet-classification-check-${host}" {
          description = "Classification gate: ${host} (${hostCfg.kind})";
          after = ["network-online.target" "fleet-classification-prewarm.service"];
          wants = ["network-online.target"];
          requires = ["fleet-classification-prewarm.service"];
          # Ordered after the previous host, so one evaluator is alive at a time.
          unitConfig.After = previous host;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.writeShellScript "fleet-classification-check-${host}" ''
              set -uo pipefail
              export NIX_CONFIG="experimental-features = nix-command flakes pipe-operators
              stalled-download-timeout = 30"
              # The prewarm unit pins one revision and fetches inputs first; a cold
              # tarball cache otherwise stalls every serialized host behind one fetch.
              pinned="$(${pkgs.coreutils}/bin/cat /run/fleet-classification-gate/ref)"
              # `--builders ""` because the check is a local echo and a gate must be
              # unable to spend remote build seconds (AGENTS.md).
              exec ${config.nix.package}/bin/nix build \
                --builders "" -L --no-link \
                "$pinned#fleetHostChecks.${system}.${host}"
            ''}";
            TimeoutStartSec = toString cfg.timeout;
            Nice = 10;
            IOSchedulingClass = "idle";
          };
        })
      active
      // {
        fleet-classification-prewarm = {
          description = "Classification gate: pin and prefetch flake inputs";
          after = ["network-online.target"];
          wants = ["network-online.target"];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.writeShellScript "fleet-classification-prewarm" ''
              set -euo pipefail
              export NIX_CONFIG="experimental-features = nix-command flakes pipe-operators
              stalled-download-timeout = 30"
              meta="$(${config.nix.package}/bin/nix flake metadata --refresh --json ${cfg.flakeRef})"
              pinned="$(printf '%s' "$meta" | ${pkgs.jq}/bin/jq -r .url)"
              if [ -z "$pinned" ] || [ "$pinned" = "null" ]; then
                echo "classification prewarm: ${cfg.flakeRef} did not resolve to a pinned url" >&2
                exit 1
              fi
              ${pkgs.coreutils}/bin/install -d -m 0755 /run/fleet-classification-gate
              printf '%s\n' "$pinned" > /run/fleet-classification-gate/ref
              exec ${config.nix.package}/bin/nix flake prefetch-inputs "$pinned"
            ''}";
            TimeoutStartSec = toString cfg.prewarmTimeout;
            Nice = 10;
            IOSchedulingClass = "idle";
          };
        };

        # The result everyone reads: one command, no loop. `systemctl is-failed`
        # exits 0 when AT LEAST ONE of the named units failed (verified on 2026-10-24:
        # two active units -> 1, one failed -> 0), so the verdict is its inverse. The
        # exit status is what the sentinel ledger records.
        fleet-classification-gate = gateJob.service;
      };

    systemd.timers.fleet-classification-gate = gateJob.timer;
  };
}

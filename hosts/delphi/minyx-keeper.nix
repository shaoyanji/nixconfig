# delphi keeps minyx (its declared `builder` in inventory) equal to main. One
# implementation, shared with `task infra:minyx:keep` —
# [`scripts/task/minyx-keeper.sh`](../../scripts/task/minyx-keeper.sh).
{
  lib,
  pkgs,
  systemdJobs,
  ...
}: let
  minyxKeeperJob = systemdJobs.mkTimerJob {} {
    description = "Deploy main to minyx over the LAN (delphi substitutes its CI-warmed closure)";
    wants = ["network-online.target"];
    after = ["network-online.target"];
    serviceConfig = {
      Type = "oneshot";
      User = "devji";
      Group = "users";
      ExecStart = lib.getExe (pkgs.writeShellApplication {
        name = "minyx-keeper";
        runtimeInputs = with pkgs; [
          bash
          coreutils
          dnsutils
          gh
          git
          nix
          nixos-rebuild
          openssh
        ];
        text = ''
          exec ${pkgs.bash}/bin/bash ${../../scripts/task/minyx-keeper.sh} "$@"
        '';
      });
      # A hang is worse than a failure here: the LAN ssh has its own timeout, and
      # this bounds the cache pull that follows it.
      TimeoutStartSec = "45min";
    };
    onCalendar = "*-*-* 06:15";
    randomizedDelaySec = "10min";
  };
in {
  # The service runs as devji (it needs that user's ssh key and the checkout) and
  # writes only the deployed rev, so the state directory must exist and be
  # writable before the first run.
  systemd.tmpfiles.rules = ["d /var/lib/minyx-keeper 0755 devji users -"];

  systemd.services.minyx-keeper = minyxKeeperJob.service;

  systemd.timers.minyx-keeper = minyxKeeperJob.timer;
}

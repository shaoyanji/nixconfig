# Battery-as-UPS telemetry and clean poweroff (EXP-014). Generalized from
# frieren's hardware.nix snippet: UPower acts at the action percent as the
# backstop, while the notice unit fires earlier, warns a peer host over ssh,
# waits out the grace period and powers off only if mains stayed gone.
{
  config,
  lib,
  pkgs,
  user,
  ...
}: let
  cfg = config.services.upsTelemetry;
  hostRecord = config.fleet.inventory.hosts.${config.networking.hostName} or {};
  hostBattery = (hostRecord.hardware or {}).battery or "";
  batteryLabel =
    if cfg.batteryPath == null
    then "an unset batteryPath"
    else cfg.batteryPath;
in {
  options.services.upsTelemetry = {
    enable = lib.mkEnableOption "battery-as-UPS telemetry and clean poweroff";

    batteryPath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/sys/class/power_supply/BAT0";
      description = ''
        The battery device under /sys/class/power_supply. No default on
        purpose: enabling this module means verifying on the host which
        device is the battery, and a host with no battery must not enable
        it at all — the assertion below refuses that shape.
      '';
    };

    percentageLow = lib.mkOption {
      type = lib.types.int;
      default = 15;
      description = "UPower low-battery percentage.";
    };

    percentageCritical = lib.mkOption {
      type = lib.types.int;
      default = 8;
      description = "UPower critical-battery percentage.";
    };

    percentageAction = lib.mkOption {
      type = lib.types.int;
      default = 5;
      description = "UPower action percentage — the backstop that fires criticalPowerAction.";
    };

    criticalPowerAction = lib.mkOption {
      type = lib.types.enum ["PowerOff" "Hibernate" "HybridSleep"];
      default = "PowerOff";
      description = "What UPower does at percentageAction.";
    };

    notice = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Warn the peer, wait out the grace period, then power off before the UPower backstop.";
      };

      thresholdPercent = lib.mkOption {
        type = lib.types.int;
        default = 7;
        description = "Discharging at or below this percentage fires the notice.";
      };

      graceSeconds = lib.mkOption {
        type = lib.types.int;
        default = 60;
        description = "How long the notice waits for mains to return before powering off.";
      };

      user = lib.mkOption {
        type = lib.types.str;
        default = "alice";
        description = "The ssh user on the peer host that receives the desktop notification.";
      };

      host = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The peer host to warn over ssh; null skips the warning but keeps the grace-and-poweroff logic.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.batteryPath != null;
        message = "services.upsTelemetry: batteryPath is unset. Verify /sys/class/power_supply on the host and name the battery device — a host with no battery device must not enable this module.";
      }
      {
        assertion = hostBattery != "";
        message = "services.upsTelemetry: ${config.networking.hostName} enables this module against ${batteryLabel}, but its inventory records no hardware.battery — there is no power-supply unit to watch, so the notice timer would exit 0 every minute instead of powering off. Disable it on this host, or record the battery in inventory.toml and name the real device.";
      }
    ];

    services.upower = {
      enable = true;
      usePercentageForPolicy = true;
      percentageLow = cfg.percentageLow;
      percentageCritical = cfg.percentageCritical;
      percentageAction = cfg.percentageAction;
      criticalPowerAction = cfg.criticalPowerAction;
    };

    systemd.services.ups-telemetry-notice = lib.mkIf cfg.notice.enable {
      description = "Warn the peer host that this host is on battery, then power off";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = pkgs.writeShellScript "ups-telemetry-notice" ''
          set -euo pipefail
          cat=${pkgs.coreutils}/bin/cat
          bat=${cfg.batteryPath}
          state=/run/ups-telemetry-notice.fired
          [ -r "$bat/capacity" ] || exit 0
          cap=$($cat "$bat/capacity")
          [ "$($cat "$bat/status")" = Discharging ] || exit 0
          [ "$cap" -le ${toString cfg.notice.thresholdPercent} ] || exit 0
          [ -e "$state" ] && exit 0
          : > "$state"
          trap 'rm -f "$state"' EXIT
          msg="Mains power is out and $(hostname) is at ''${cap}%. Plug it back in: it powers off in ${toString cfg.notice.graceSeconds} s."
          ${lib.optionalString (cfg.notice.host != null) ''
            ${pkgs.util-linux}/bin/runuser -u ${user.name} -- \
              ${pkgs.coreutils}/bin/env HOME=${config.users.users.${user.name}.home} \
              ${pkgs.openssh}/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
                -o ConnectTimeout=10 ${cfg.notice.user}@${cfg.notice.host} \
                "XDG_RUNTIME_DIR=/run/user/\$(id -u) busctl --user call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications Notify susssasa{sv}i frieren 0 none '$(hostname): battery low' \"$msg\" 0 0 0" \
              || echo "ups-telemetry-notice: ${cfg.notice.user}@${cfg.notice.host} unreachable" >&2
          ''}
          ${pkgs.coreutils}/bin/sleep ${toString cfg.notice.graceSeconds}
          [ "$($cat "$bat/status")" = Discharging ] || { echo "ups-telemetry-notice: mains restored, staying up"; exit 0; }
          ${pkgs.systemd}/bin/systemctl poweroff
        '';
      };
    };

    systemd.timers.ups-telemetry-notice = lib.mkIf cfg.notice.enable {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "1min";
      };
    };
  };
}

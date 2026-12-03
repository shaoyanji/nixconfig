{
  config,
  lib,
  pkgs,
  fleetHost ? "",
  inventory ? {},
  ...
}: let
  cfg = config.services.fleetSentinelPush;
  frierenTailscaleIp = inventory.hosts.frieren.network.tailscale_ip;

  report = pkgs.writeShellApplication {
    name = "fleet-sentinel-user-report";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gawk
      jq
      systemd
    ];
    # modules/services/fleet-sentinel-verdict.sh: one neutral set for both.
    text =
      builtins.readFile ../services/fleet-sentinel-verdict.sh
      + "\n"
      + builtins.readFile ./fleet-sentinel-push.sh;
  };
in {
  options.services.fleetSentinelPush = {
    enable = lib.mkEnableOption "user-scope fleet sentinel status push";

    hostName = lib.mkOption {
      type = lib.types.str;
      default = fleetHost;
      description = "Fleet host name written into the pushed sentinel event.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      default = "http://frieren.lan/sentinel/ingest";
      description = "Existing fleet-sentinel ingest endpoint.";
    };

    resolve = lib.mkOption {
      type = lib.types.str;
      default = "frieren.lan:80:${frierenTailscaleIp}";
      description = ''
        curl --resolve triple for the ingest host. Home Manager cannot write
        /etc/hosts, so the endpoint name and tailnet address travel together.
      '';
    };

    tokenSecret = lib.mkOption {
      type = lib.types.str;
      default = "agent-turns-token";
      description = "sops secret holding the bearer accepted by fleet-sentinel ingest.";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "15min";
      description = "systemd interval between sentinel pushes.";
    };

    generationLink = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.local/state/nix/profiles/home-manager";
      description = "Home Manager generation symlink whose own mtime is activation time.";
    };

    generationMaxAgeHours = lib.mkOption {
      type = lib.types.float;
      default = 72.0;
      description = "Degrade when the active Home Manager generation is older than this.";
    };

    degradeOnDiskPct = lib.mkOption {
      type = lib.types.ints.between 50 99;
      default = 90;
      description = "Degrade when a watched filesystem is at or above this percentage.";
    };

    ignoreFailedUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Units whose failed or bad-setting state is expected; user units may be qualified user@<name>:<unit>.";
    };

    watchUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["tailscaled.service"];
      description = "System units whose last Result is projected into jobs.";
    };

    watchUserUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["lumi-home-manager-update.service"];
      description = "Current user's units whose last Result is projected into jobs.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    assertions = [
      {
        assertion = cfg.hostName != "";
        message = "services.fleetSentinelPush.hostName must name the fleet host";
      }
    ];

    sops.secrets.${cfg.tokenSecret} = {};

    systemd.user.services.fleet-sentinel-push = {
      Unit = {
        Description = "Push user-observed fleet sentinel status";
        Wants = ["sops-nix.service"];
        After = ["sops-nix.service"];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${report}/bin/fleet-sentinel-user-report";
        TimeoutStartSec = "2min";
        MemoryMax = "64M";
        CPUQuota = "20%";
        NoNewPrivileges = true;
        PrivateTmp = true;
        Environment = [
          "FLEET_SENTINEL_HOST=${cfg.hostName}"
          "FLEET_SENTINEL_TOKEN_FILE=${config.sops.secrets.${cfg.tokenSecret}.path}"
          "FLEET_SENTINEL_PUSH_URL=${cfg.url}"
          "FLEET_SENTINEL_RESOLVE=${cfg.resolve}"
          "FLEET_SENTINEL_GENERATION_LINK=${cfg.generationLink}"
          "FLEET_SENTINEL_GENERATION_MAX_AGE_HOURS=${toString cfg.generationMaxAgeHours}"
          "FLEET_SENTINEL_DEGRADE_ON_DISK_PCT=${toString cfg.degradeOnDiskPct}"
          "FLEET_SENTINEL_IGNORE_UNITS=${lib.concatStringsSep "," cfg.ignoreFailedUnits}"
          "FLEET_SENTINEL_WATCH_SYSTEM=${lib.concatStringsSep "," cfg.watchUnits}"
          "FLEET_SENTINEL_WATCH_USER=${lib.concatStringsSep "," cfg.watchUserUnits}"
        ];
      };
    };

    systemd.user.timers.fleet-sentinel-push = {
      Unit.Description = "Push user-observed fleet sentinel status";
      Timer = {
        OnBootSec = "3min";
        OnUnitActiveSec = cfg.interval;
        Persistent = true;
        RandomizedDelaySec = "45s";
      };
      Install.WantedBy = ["timers.target"];
    };
  };
}

{
  pkgs,
  lib,
  config,
  ...
}: let
  cfg = config.programs.a2a-worker;
  src = ../../../scripts/a2a-worker;
  repoList = lib.concatStringsSep "," (lib.mapAttrsToList (n: p: "${n}=${p}") cfg.repos);
  agentPath = lib.makeBinPath [pkgs.git pkgs.tmux pkgs.bash pkgs.coreutils pkgs.jq pkgs.curl];
in {
  options.programs.a2a-worker = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Run the A2A coding-handoff worker as a systemd user service.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 9900;
      description = "TCP port the worker listens on.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address; set the tailnet address to accept peers.";
    };
    agentName = lib.mkOption {
      type = lib.types.str;
      default = "a2a-worker";
      description = "Name in the Agent Card and the xs source of the worker's turns.";
    };
    repos = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      description = "Repo name to absolute checkout path; the only repos a task may name.";
    };
    lanes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Allowed lane names; empty accepts any name matching ^[a-z0-9-]{1,32}$.";
    };
    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "%S/a2a-worker";
      description = "Worktrees, briefs and the dedupe store; %S is the user state dir.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "%h/.config/a2a-worker/worker.env";
      description = "Absolute runtime path, or one starting with the systemd %h/ specifier (outside the Nix store) of a file holding A2A_WORKER_TOKENS and AGENT_TURNS_TOKEN; never the values. A string, so the file is not copied into the store.";
    };
    xsUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "XS_TURNS_URL for the xs poster; null keeps the poster's default.";
    };
    xsCommand = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Executable that posts one xs turn from the environment (xs-turn-post.sh wrapper).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.environmentFile != null && cfg.repos != {};
        message = "programs.a2a-worker needs environmentFile (tokens) and at least one repo.";
      }
      {
        assertion = cfg.environmentFile == null || ((lib.hasPrefix "/" cfg.environmentFile || lib.hasPrefix "%h/" cfg.environmentFile) && !(lib.hasPrefix "/nix/store" cfg.environmentFile));
        message = "programs.a2a-worker.environmentFile must be an absolute runtime path or start with %h/, and must not be under /nix/store.";
      }
    ];

    systemd.user.services.a2a-worker = {
      Unit = {
        Description = "A2A coding-handoff worker";
        After = ["network-online.target"];
      };
      Service = {
        ExecStart = "${pkgs.python3}/bin/python3 ${src}/a2a_worker.py";
        EnvironmentFile = cfg.environmentFile;
        Environment =
          [
            "PATH=${agentPath}:%h/.nix-profile/bin"
            "A2A_HOST=${cfg.host}"
            "A2A_PORT=${toString cfg.port}"
            "A2A_AGENT_NAME=${cfg.agentName}"
            "A2A_WORKER_REPOS=${repoList}"
            "A2A_WORKER_LANES=${lib.concatStringsSep "," cfg.lanes}"
            "A2A_WORKER_STATE=${cfg.stateDir}"
            "A2A_WORKER_LAUNCH=${src}/launch.sh"
            "A2A_WORKER_REPORT=${src}/report.sh"
            "TMUX_TMPDIR=%t"
          ]
          ++ lib.optional (cfg.xsCommand != null) "A2A_WORKER_XS_CMD=${cfg.xsCommand}"
          ++ lib.optional (cfg.xsUrl != null) "XS_TURNS_URL=${cfg.xsUrl}";
        Restart = "on-failure";
        RestartSec = 5;
        KillMode = "process";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        PrivateTmp = true;
        ReadWritePaths = ["-${cfg.stateDir}" "%t" "%h/.config" "%h/.local" "%h/.cache"] ++ map (p: "-${p}") (lib.attrValues cfg.repos);
      };
      Install.WantedBy = ["default.target"];
    };
  };
}

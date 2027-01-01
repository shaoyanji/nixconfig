# Reusable NixOS profile for Hermes agent environment, flexible YAML config, and secret templating.
{
  self,
  config,
  lib,
  pkgs,
  user,
  ...
}: let
  cfg = config.profiles.hermes;
  apiEnabled = cfg.gateway.servePort != null;
  apiPort = 8642;
  dashboardEnabled = cfg.dashboard.servePort != null;
  dashboardPort = 9119;
  # Hermes Webapp (issue 72, docs/hermes-webapp-9120.md): gateway-served on 9120.
  webappEnabled = cfg.webapp.servePort != null;
  webappPort = 9120;
  tailnetHost = config.services.servicePortal.tailnetHost;
  a2aEnabled = cfg.a2a.enable;
  a2aAgentName =
    if cfg.a2a.agentName != null
    then cfg.a2a.agentName
    else config.networking.hostName;
  a2aPublicUrl =
    if cfg.a2a.servePort != null && tailnetHost != null
    then "https://${tailnetHost}:${toString cfg.a2a.servePort}"
    else null;
  seedDashboardPassword = pkgs.writeShellScript "seed-hermes-dashboard-password" ''
    set -eu
    file="$STATE_DIRECTORY/dashboard.env"
    if [ ! -s "$file" ]; then
      umask 077
      password="$(${pkgs.openssl}/bin/openssl rand -hex 32)"
      printf 'HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=%s\n' "$password" > "$file.tmp"
      ${pkgs.coreutils}/bin/mv -f "$file.tmp" "$file"
    fi
  '';
  seedApiKey = pkgs.writeShellScript "seed-hermes-api-key" ''
    set -eu
    file="$STATE_DIRECTORY/api.env"
    if [ ! -s "$file" ]; then
      umask 077
      key="$(${pkgs.openssl}/bin/openssl rand -hex 32)"
      printf 'API_SERVER_KEY=%s\n' "$key" > "$file.tmp"
      ${pkgs.coreutils}/bin/mv -f "$file.tmp" "$file"
    fi
  '';
in {
  options.profiles.hermes = {
    enable = lib.mkEnableOption "Hermes agent environment and isolated secrets";

    telegramSecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Host-specific SOPS secret name containing the Telegram bot token and allowed users.
        If null, no Telegram token is injected into hermes.env, preventing multi-client bot polling conflicts.
        Only gateway hosts (such as frieren) should set this.
      '';
    };

    envPath = lib.mkOption {
      type = lib.types.str;
      default = "${user.home}/.config/hermes/hermes.env";
      description = "Destination path for the assembled hermes .env file.";
    };

    agentTimeout = lib.mkOption {
      type = lib.types.int;
      default = 0;
      description = "HERMES_AGENT_TIMEOUT setting (0 for unlimited).";
    };

    # Model, display, fallback and arbitrary YAML settings are deliberately not
    # options here. The YAML is authored in modules/user/ai/hermes-persona/
    # config.yaml and symlinked to ~/.hermes/config.yaml by hermes-user.nix, so
    # an option naming a YAML key would write no file: `model`, `display`,
    # `fallbackProviders` and `extraYamlConfig` existed in that shape and were
    # read by nobody. Edit the persona file. (Removed 2026-11-05; `hermes
    # doctor` now reports that file as v51, which is the version to keep.)

    gateway = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the background messaging gateway daemon (Telegram/Discord/SimpleX).";
      };
      servePort = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Tailnet HTTPS port for the authenticated gateway API, or null to leave it disabled.";
      };
    };

    dashboard.servePort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      description = "Tailnet HTTPS port for the Hermes web dashboard, or null to leave it disabled.";
    };

    webapp.servePort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      description = "Tailnet HTTPS port for the Hermes Webapp (127.0.0.1:9120), or null to leave it disabled.";
    };

    simplex = {
      daemon = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to run simplex-chat as a background WebSocket daemon.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 5225;
        description = "Port for the simplex-chat WebSocket daemon.";
      };
    };

    a2a = {
      enable = lib.mkEnableOption "A2A (Agent-to-Agent) inbound server and outbound peer tools";
      port = lib.mkOption {
        type = lib.types.port;
        default = 9900;
        description = "Loopback port the Hermes gateway listens on for inbound A2A.";
      };
      replyTimeout = lib.mkOption {
        type = lib.types.int;
        default = 600;
        description = ''
          A2A_REPLY_TIMEOUT: seconds an inbound A2A task waits for the agent's
          reply. This is the key Hermes v1.1.1 actually reads
          (plugins/platforms/a2a/adapter.py `_reply_timeout()`, upstream
          default 300) and it also sets the floor of the orphan-task sweep.
          It is an environment variable, not `gateway.platforms.a2a.extra.*`
          (which reads only port, advertised_toolsets and agents).
          A2A carries short control/handoff envelopes only; bulk transfers
          go through files, SSH or git, never one long LLM turn.
        '';
      };
      servePort = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Tailnet HTTPS port for the loopback A2A server, or null to leave it unexposed.";
      };
      agentName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Name advertised on the A2A Agent Card; null uses networking.hostName.";
      };
      peerName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Remote peer identity accepted by A2A_TRUSTED_PEERS and A2A_PEER_TOKENS.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions =
      lib.optional apiEnabled {
        assertion = config.home-manager.users.${user.name}.programs.hermes-user.gateway.enable && config.services.servicePortal.enable;
        message = "profiles.hermes.gateway.servePort requires the Hermes gateway and service portal.";
      }
      ++ lib.optional dashboardEnabled {
        assertion = config.services.servicePortal.enable && tailnetHost != null;
        message = "profiles.hermes.dashboard.servePort requires the service portal with a tailnet hostname.";
      }
      ++ lib.optional webappEnabled {
        assertion = config.services.servicePortal.enable && tailnetHost != null;
        message = "profiles.hermes.webapp.servePort requires the service portal with a tailnet hostname.";
      }
      ++ lib.optional a2aEnabled {
        assertion = config.home-manager.users.${user.name}.programs.hermes-user.gateway.enable && config.services.servicePortal.enable && tailnetHost != null && cfg.a2a.servePort != null && cfg.a2a.peerName != null;
        message = "profiles.hermes.a2a requires the Hermes gateway, service portal with a tailnet hostname, a servePort and a peerName.";
      };

    services.servicePortal.mounts.hermes-api = lib.mkIf apiEnabled {
      port = cfg.gateway.servePort;
      upstream = "http://127.0.0.1:${toString apiPort}";
      title = "Hermes gateway API";
      hideCard = true;
    };
    services.servicePortal.mounts.hermes-dashboard = lib.mkIf dashboardEnabled {
      port = cfg.dashboard.servePort;
      upstream = "http://127.0.0.1:${toString dashboardPort}";
      title = "Hermes dashboard";
      hideCard = true;
    };
    services.servicePortal.mounts.hermes-webapp = lib.mkIf webappEnabled {
      port = cfg.webapp.servePort;
      upstream = "http://127.0.0.1:${toString webappPort}";
      title = "Hermes Webapp";
      hideCard = true;
    };
    services.servicePortal.mounts.hermes-a2a = lib.mkIf (a2aEnabled && cfg.a2a.servePort != null) {
      port = cfg.a2a.servePort;
      upstream = "http://127.0.0.1:${toString cfg.a2a.port}";
      title = "Hermes A2A";
      hideCard = true;
    };
    users.users.${user.name}.linger = lib.mkIf (apiEnabled || dashboardEnabled) true;

    # 1. Base shared AI services environment and optional host Telegram secret
    sops.secrets = lib.mkMerge [
      {
        "ai-services-shared-env" = {
          owner = "devji";
          group = "users";
          mode = "0400";
        };
      }
      (lib.mkIf (cfg.telegramSecret != null) {
        "${cfg.telegramSecret}" = {
          owner = "devji";
          group = "users";
          mode = "0400";
        };
      })
    ];

    # 2. Assemble ~/.hermes/.env directly via SOPS template
    sops.templates."hermes.env" = {
      owner = "devji";
      group = "users";
      mode = "0400";
      path = cfg.envPath;
      content = ''
        ${config.sops.placeholder."ai-services-shared-env"}
        HERMES_AGENT_TIMEOUT=${toString cfg.agentTimeout}
        ${lib.optionalString (cfg.telegramSecret != null) config.sops.placeholder."${cfg.telegramSecret}"}
        ${lib.optionalString a2aEnabled ''
          A2A_HOST=127.0.0.1
          A2A_PORT=${toString cfg.a2a.port}
          A2A_AGENT_NAME=${a2aAgentName}
          A2A_TRUSTED_PEERS=${cfg.a2a.peerName}
          A2A_PUBLIC_URL=${a2aPublicUrl}
          A2A_REPLY_TIMEOUT=${toString cfg.a2a.replyTimeout}
        ''}
      '';
    };

    # 3. Exclusively share home-manager module with hosts that enable profiles.hermes
    home-manager.sharedModules = [
      self.modules."user.ai.hermes-user"
    ];

    home-manager.users.${user.name} = {
      systemd.user.services.hermes-gateway.Service = lib.mkIf apiEnabled {
        StateDirectory = "hermes-api";
        StateDirectoryMode = "0700";
        ExecStartPre = [seedApiKey.outPath];
        EnvironmentFile = lib.mkAfter ["-%S/hermes-api/api.env"];
        Environment = [
          "API_SERVER_HOST=127.0.0.1"
          "API_SERVER_PORT=${toString apiPort}"
        ];
      };
      systemd.user.services.hermes-dashboard = lib.mkIf dashboardEnabled {
        Unit.Description = "Hermes web dashboard";
        Install.WantedBy = ["default.target"];
        Service = {
          ExecStart = "${pkgs.llm-agents.hermes-agent}/bin/hermes dashboard --host 127.0.0.1 --port ${toString dashboardPort} --no-open --skip-build";
          Restart = "on-failure";
          RestartSec = 5;
          StateDirectory = "hermes-dashboard";
          StateDirectoryMode = "0700";
          ExecStartPre = [seedDashboardPassword.outPath];
          EnvironmentFile = ["-%S/hermes-dashboard/dashboard.env"];
          Environment = [
            "HERMES_HOME=${user.home}/.hermes"
            "HERMES_DASHBOARD_PUBLIC_URL=https://${toString tailnetHost}:${toString cfg.dashboard.servePort}"
            "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=${user.name}"
          ];
        };
      };
      programs.hermes-user = {
        enable = lib.mkDefault true;
        gateway.enable = lib.mkDefault cfg.gateway.enable;
        simplex.daemon = lib.mkDefault cfg.simplex.daemon;
        simplex.port = lib.mkDefault cfg.simplex.port;
        envFile = lib.mkDefault "/run/secrets/rendered/hermes.env";
      };
    };
  };
}

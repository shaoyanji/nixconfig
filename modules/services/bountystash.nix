{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  cfg = config.services.bountystash;
  system = pkgs.stdenv.hostPlatform.system;
  packages = inputs.bountystash.packages.${system};
  migrations = "${inputs.bountystash}/db/migrations";
  stateDir = "/var/lib/${cfg.stateDirectory}";

  migrate = pkgs.writeShellApplication {
    name = "bountystash-migrate";
    runtimeInputs = [pkgs.postgresql pkgs.coreutils];
    text = ''
      set -euo pipefail
      url="$DATABASE_URL"
      psql "$url" -v ON_ERROR_STOP=1 -c "CREATE TABLE IF NOT EXISTS bountystash_schema_migrations (name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT NOW());" >/dev/null
      for f in ${migrations}/*.sql; do
        name=$(basename "$f")
        done_row=$(psql "$url" -tAc "SELECT 1 FROM bountystash_schema_migrations WHERE name = '$name'")
        if [ "$done_row" = "1" ]; then
          continue
        fi
        psql "$url" -v ON_ERROR_STOP=1 -f "$f" >/dev/null
        psql "$url" -v ON_ERROR_STOP=1 -c "INSERT INTO bountystash_schema_migrations (name) VALUES ('$name');" >/dev/null
      done
    '';
  };

  proxyHeaders = ''
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
  '';
in {
  options.services.bountystash = {
    enable = lib.mkEnableOption "bountystash web, console-api and cve-sync";

    domain = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Public domain served by the nginx vhost with ACME TLS.";
    };

    webPort = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = "Port the web intake binary listens on.";
    };

    consolePort = lib.mkOption {
      type = lib.types.port;
      default = 3001;
      description = "Port the console-api binary listens on.";
    };

    database = lib.mkOption {
      type = lib.types.str;
      default = "bountystash";
      description = "PostgreSQL database name.";
    };

    userName = lib.mkOption {
      type = lib.types.str;
      default = "bountystash";
      description = "System and PostgreSQL role owning the service.";
    };

    stateDirectory = lib.mkOption {
      type = lib.types.str;
      default = "bountystash";
      description = "systemd StateDirectory and home for the service user.";
    };

    localPostgres = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run a local PostgreSQL server for bountystash instead of the managed Neon database.";
      };
    };

    cveSync = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run cve-sync on a timer.";
      };

      schedule = lib.mkOption {
        type = lib.types.str;
        default = "daily";
        description = "systemd OnCalendar for the cve-sync timer.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${cfg.userName} = {};
    users.users.${cfg.userName} = {
      isSystemUser = true;
      group = cfg.userName;
      home = stateDir;
      description = "Bountystash service";
    };

    services.postgresql = lib.mkIf cfg.localPostgres.enable {
      enable = true;
      ensureDatabases = [cfg.database];
      ensureUsers = [
        {
          name = cfg.userName;
          ensureDBOwnership = true;
        }
      ];
    };

    sops.secrets."resend-api-key" = {
      sopsFile = ../secrets.yaml;
      mode = "0400";
    };

    sops.secrets."bountystash-database-url" = {
      sopsFile = ../secrets.yaml;
      mode = "0400";
    };

    sops.templates."bountystash-console.env" = {
      owner = cfg.userName;
      group = cfg.userName;
      mode = "0400";
      content = ''
        RESEND_API_KEY=${config.sops.placeholder."resend-api-key"}
      '';
    };

    sops.templates."bountystash-database.env" = {
      owner = cfg.userName;
      group = cfg.userName;
      mode = "0400";
      content = ''
        DATABASE_URL=${config.sops.placeholder."bountystash-database-url"}
      '';
    };

    systemd.services.bountystash-migrate = {
      description = "Apply bountystash PostgreSQL migrations";
      wantedBy = ["multi-user.target"];
      after = lib.optionals cfg.localPostgres.enable ["postgresql.service" "postgresql-setup.service"];
      requires = lib.optionals cfg.localPostgres.enable ["postgresql.service" "postgresql-setup.service"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = cfg.userName;
        Group = cfg.userName;
        EnvironmentFile = [config.sops.templates."bountystash-database.env".path];
        ExecStart = lib.getExe migrate;
        UMask = "0027";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
      };
    };

    systemd.services.bountystash-web = {
      description = "Bountystash web intake app";
      wantedBy = ["multi-user.target"];
      wants = ["network-online.target"];
      after = ["network-online.target" "bountystash-migrate.service"];
      requires = ["bountystash-migrate.service"];
      unitConfig.X-Fleet-Role = "daemon";
      serviceConfig = {
        Type = "simple";
        User = cfg.userName;
        Group = cfg.userName;
        StateDirectory = cfg.stateDirectory;
        StateDirectoryMode = "0750";
        WorkingDirectory = "%S/${cfg.stateDirectory}";
        Environment = [
          "PORT=${toString cfg.webPort}"
        ];
        EnvironmentFile = [config.sops.templates."bountystash-database.env".path];
        ExecStart = "${packages.web}/bin/web";
        Restart = "on-failure";
        RestartSec = 5;
        TimeoutStopSec = 20;
        UMask = "0027";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        MemoryHigh = "256M";
        MemoryMax = "512M";
      };
    };

    systemd.services.bountystash-console-api = {
      description = "Bountystash console API";
      wantedBy = ["multi-user.target"];
      wants = ["network-online.target"];
      after = ["network-online.target" "bountystash-migrate.service"];
      requires = ["bountystash-migrate.service"];
      unitConfig.X-Fleet-Role = "daemon";
      serviceConfig = {
        Type = "simple";
        User = cfg.userName;
        Group = cfg.userName;
        StateDirectory = cfg.stateDirectory;
        StateDirectoryMode = "0750";
        WorkingDirectory = "%S/${cfg.stateDirectory}";
        Environment = [
          "PORT=${toString cfg.consolePort}"
          "ALLOWED_ORIGINS=https://app.bountystash.com,https://bountystash.com,https://www.bountystash.com,https://cv-resume-40q.pages.dev"
        ];
        EnvironmentFile = [
          config.sops.templates."bountystash-console.env".path
          config.sops.templates."bountystash-database.env".path
        ];
        ExecStart = "${packages.console-api}/bin/console-api";
        Restart = "on-failure";
        RestartSec = 5;
        TimeoutStopSec = 20;
        UMask = "0027";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        MemoryHigh = "128M";
        MemoryMax = "256M";
      };
    };

    systemd.services.bountystash-cve-sync = lib.mkIf cfg.cveSync.enable {
      description = "Sync NVD, KEV and EPSS vulnerability intelligence into bountystash";
      wants = ["network-online.target"];
      after = ["network-online.target" "bountystash-migrate.service"] ++ lib.optionals cfg.localPostgres.enable ["postgresql.service"];
      requires = ["bountystash-migrate.service"];
      serviceConfig = {
        Type = "oneshot";
        User = cfg.userName;
        Group = cfg.userName;
        EnvironmentFile = [config.sops.templates."bountystash-database.env".path];
        ExecStart = "${packages.cve-sync}/bin/cve-sync";
        TimeoutStartSec = "45min";
        UMask = "0027";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        MemoryHigh = "256M";
        MemoryMax = "512M";
      };
    };

    systemd.timers.bountystash-cve-sync = lib.mkIf cfg.cveSync.enable {
      description = "Timer for bountystash cve-sync";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = cfg.cveSync.schedule;
        Persistent = true;
        RandomizedDelaySec = "10m";
      };
    };

    services.nginx.virtualHosts = lib.mkIf (cfg.domain != null) {
      ${cfg.domain} = {
        enableACME = true;
        forceSSL = true;
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
            extraConfig = proxyHeaders;
          };
          "= /healthz" = {
            proxyPass = "http://127.0.0.1:${toString cfg.webPort}/healthz";
            extraConfig = proxyHeaders;
          };
          "/console-api/" = {
            proxyPass = "http://127.0.0.1:${toString cfg.consolePort}/";
            extraConfig =
              proxyHeaders
              + ''
                proxy_buffering off;
              '';
          };
          "^~ /console-api/admin" = {
            extraConfig = "return 404;";
          };
        };
      };
    };
  };
}

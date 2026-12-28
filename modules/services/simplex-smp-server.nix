# `services.simplex-smp-server`: SimpleX SMP relay under systemd, TLS from the proxy.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.simplex-smp-server;
  firstHost = builtins.head (cfg.hosts ++ [""]);
  hostFlag =
    if builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+" firstHost != null
    then "--ip"
    else "--fqdn";
in {
  options.services.simplex-smp-server = {
    enable = lib.mkEnableOption "SimpleX Messaging Protocol (SMP) server broker";

    package = lib.mkPackageOption pkgs "smp-server" {};

    port = lib.mkOption {
      type = lib.types.port;
      default = 5223;
      description = "Port to listen on for incoming SMP TLS connections.";
    };

    hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["smp.example.ts.net"];
      description = ''
        Names or IPv4 addresses the server advertises in `host =`. The first
        is the TLS certificate Common Name at first init (`--ip` for an
        address, `--fqdn` for a name); all of them are written to the ini.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to open the SMP server port in the firewall.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.hosts != [];
        message = "services.simplex-smp-server.hosts must name at least one address or DNS name.";
      }
      {
        assertion = lib.all (h: builtins.match "[A-Za-z0-9.-]+" h != null) cfg.hosts;
        message = "services.simplex-smp-server.hosts entries may hold only letters, digits, dots and hyphens.";
      }
    ];

    users.users.smp = {
      isSystemUser = true;
      group = "smp";
      home = "/var/lib/simplex";
      createHome = true;
    };
    users.groups.smp = {};

    systemd.tmpfiles.rules = [
      "d /etc/opt 0755 root root -"
      "d /etc/opt/simplex 0750 smp smp -"
      "d /var/opt 0755 root root -"
      "d /var/opt/simplex 0750 smp smp -"
      "d /var/lib/simplex 0750 smp smp -"
    ];

    systemd.services.smp-server = {
      unitConfig.X-Fleet-Role = "daemon";
      description = "SimpleX SMP Server";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target"];
      wants = ["network-online.target"];

      path = with pkgs; [
        cfg.package
        openssl
        coreutils
        gnused
        bash
      ];

      preStart = ''
        if [ ! -f /etc/opt/simplex/smp-server.ini ]; then
          echo "Initializing SimpleX SMP server..."
          ${cfg.package}/bin/smp-server init -y \
            ${hostFlag} ${firstHost} \
            --disable-web \
            --no-password

          # Restrict listening port to configured port only (prevent colliding on 443 with nginx)
          sed -i 's/^port = .*/port = ${toString cfg.port}/' /etc/opt/simplex/smp-server.ini

          # Ensure source_code property is set under [INFORMATION]
          if ! grep -q "^source_code" /etc/opt/simplex/smp-server.ini; then
            sed -i '/^\[INFORMATION\]/a source_code = https://github.com/simplex-chat/simplexmq' /etc/opt/simplex/smp-server.ini
          fi

          ${lib.optionalString (lib.length cfg.hosts > 1) ''
          # If tailscaleIp is defined, advertise both LAN and Tailscale IPs in transport host
          sed -i 's/^host = .*/host = ${lib.concatStringsSep "," cfg.hosts}/' /etc/opt/simplex/smp-server.ini
        ''}
        fi
      '';

      serviceConfig = {
        User = "smp";
        Group = "smp";
        ExecStart = "${cfg.package}/bin/smp-server start";
        Restart = "always";
        RestartSec = 5;
        LimitNOFILE = 65535;
        KillSignal = "SIGINT";
        TimeoutStopSec = "infinity";
        WorkingDirectory = "/var/lib/simplex";
        StandardOutput = "journal";
        StandardError = "journal";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        CapabilityBoundingSet = "";
        ReadWritePaths = ["/etc/opt/simplex" "/var/opt/simplex" "/var/lib/simplex"];
        MemoryMax = "512M";
      };
    };

    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [cfg.port];
  };
}

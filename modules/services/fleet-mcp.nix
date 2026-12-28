{
  config,
  lib,
  pkgs,
  inputs,
  user,
  ...
}: let
  cfg = config.services.fleetMcp;

  package = inputs.fleet-mcp.packages.${pkgs.stdenv.hostPlatform.system}.fleet-mcp;

  home = config.users.users.${user.name}.home;

  # Sandbox peers come from inventory.toml; the probe dials the tailnet name.
  peers =
    ["vera" "hoody" "nl-ams04"]
    |> map (key: let
      h = config.fleet.inventory.hosts.${key};
      name =
        if h.network.tailscale_hostname != ""
        then h.network.tailscale_hostname
        else key;
      sshd = lib.findFirst (s: s.name == "sshd") {port = 22;} h.software.services;
    in {
      inherit name;
      ip = h.network.tailscale_ip;
      port =
        if sshd.port == null
        then 22
        else sshd.port;
    });
in {
  options.services.fleetMcp = {
    enable = lib.mkEnableOption "fleet-mcp (the nixconfig fleet MCP server) as a user systemd unit";
    port = lib.mkOption {
      type = lib.types.port;
      default = 8108;
      description = "Loopback port for fleet-mcp.";
    };
    powerEnabled = lib.mkEnableOption "real power execution (fleet_wake / fleet_shutdown) through the frieren relay";
    sandboxHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["clanker"] ++ map (p: "${p.name}:${toString p.port}") peers ++ ["gh"];
      description = "Allowlisted sandbox offload hosts (name or name:port); `clanker` uses the local runner, `gh` uses SANDBOX_GH_CODESPACE. The sandbox_hosts probe dials these names directly — no ~/.ssh/config, no MagicDNS — so each SSH name must resolve via DNS or networking.extraHosts.";
    };
    ghCodespace = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "GitHub Codespace name (or comma-separated list) exposed as the `gh` sandbox host via `gh cs ssh` using host gh auth.";
    };
  };

  config = lib.mkIf cfg.enable {
    networking.extraHosts = lib.concatMapStringsSep "\n" (p: "${p.ip} ${p.name}") peers + "\n";

    assertions = [
      {
        assertion = config.services.agentTurns.enable;
        message = "services.fleetMcp reads the agent-turns token: enable services.agentTurns on this host.";
      }
    ];

    sops.secrets."fleet-mcp-token" = {
      sopsFile = ../../modules/secrets.yaml;
      key = "fleet-mcp-token";
      owner = user.name;
      group = "users";
      mode = "0400";
    };

    sops.templates."fleet-mcp.env" = {
      owner = user.name;
      group = "users";
      mode = "0400";
      content = ''
        FLEET_MCP_TOKEN=${config.sops.placeholder."fleet-mcp-token"}
        AGENT_TURNS_TOKEN=${config.sops.placeholder."agent-turns-token"}
        APPFLOW_BOARD_BEARER=${config.sops.placeholder."appflow-board-bearer"}
      '';
    };

    systemd.user.services.fleet-mcp = {
      description = "fleet-mcp — nixconfig fleet MCP server (127.0.0.1:8108)";
      wantedBy = ["default.target"];
      unitConfig.ConditionUser = user.name;
      serviceConfig = {
        ExecStart = "${package}/bin/fleet-mcp";
        EnvironmentFile = config.sops.templates."fleet-mcp.env".path;
        Environment = [
          "PORT=${toString cfg.port}"
          "NIXCONFIG_DIR=${home}/Documents/nixconfig"
          "PUBLIC_URL=https://fleet.bountystash.com"
          "TAILNET_URL=https://delphi.cloudforest-kardashev.ts.net:8470"
          "PATH=/etc/profiles/per-user/${user.name}/bin:/run/current-system/sw/bin:/run/wrappers/bin:/usr/local/bin:/usr/bin:/bin"
          "FLEET_MAIL_ATLAS_URL=http://127.0.0.1:8085"
          "FLEET_APPFLOW_URL=http://127.0.0.1:8462"
          "FLEET_APPFLOW_API_URL=http://127.0.0.1:8080"
          "FLEET_JOBS_URL=http://127.0.0.1:8101"
          "FLEET_AGENT_TURNS_URL=http://127.0.0.1:8093"
          "FLEET_CONTROL_HOST=delphi"
          "FLEET_RELAY_HOST=frieren"
          "FLEET_DENY_SHUTDOWN_HOSTS=delphi,frieren"
          "FLEET_SENTINEL_PEER_NAME=frieren"
          "FLEET_SENTINEL_URL=https://100.97.61.65/sentinel/status.json"
          "FLEET_SENTINEL_LOCAL_URL=http://127.0.0.1/sentinel/status.json"
          "FLEET_GATUS_URL=http://127.0.0.1:8181"
          "FLEET_TAILNET_DOMAIN=cloudforest-kardashev.ts.net"
          "FLEET_TOOLSETS=all"
          "FLEET_READONLY=false"
          "FLEET_DEPLOY_ENABLED=true"
          "FLEET_DEPLOY_SUDO=/run/wrappers/bin/sudo"
          "FLEET_LOG_LEVEL=info"
          "FLEET_LOG_FORMAT=json"
          "FLEET_POWER_ENABLED=${lib.boolToString cfg.powerEnabled}"
          "FLEET_POWER_RELAY=devji@100.97.61.65"
          "FLEET_POWER_RELAY_KEY=${home}/.config/fleet-mcp/power_key"
          "FLEET_POWER_RELAY_KNOWN_HOSTS=${home}/.config/fleet-mcp/power_known_hosts"
          "FLEET_POWER_AUDIT_LOG=${home}/.local/state/fleet-mcp/power-audit.jsonl"
          "TMUX_TMPDIR=/run/user/1000"
          "FLEET_TURNS_DASHBOARD_URL=http://127.0.0.1:8099"
          "FLEET_AGENT_CONTROL_ENABLED=true"
          "FLEET_AGENT_AUDIT_LOG=${home}/.local/state/fleet-mcp/agent-audit.jsonl"
          "PANE_BACKOFF_STATE=${home}/.local/state/agent-panes/backoff.json"
          "FLEET_LEASE_STATE=${home}/.local/state/fleet-mcp/leases.json"
          "SANDBOX_HOSTS=${lib.concatStringsSep "," cfg.sandboxHosts}"
          "SANDBOX_GH_CODESPACE=${cfg.ghCodespace}"
          "SANDBOX_HTTP_HOST=clanker"
          "SANDBOX_HTTP_URL=http://127.0.0.1:8104"
          "SANDBOX_AUDIT_LOG=${home}/.local/state/fleet-mcp/sandbox-audit.jsonl"
        ];
        Restart = "on-failure";
        RestartSec = 2;
      };
    };
  };
}

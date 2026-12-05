# modules/user/ai/mcp-node-deps.nix — declarative Node/MCP runtime for Hermes and agents.
{
  lib,
  pkgs,
  config,
  ...
}: let
  cfg = config.programs.agentNodeMcp;
  prefixDir = "${config.home.homeDirectory}/${cfg.prefixRel}";
  cacheDir = "${config.home.homeDirectory}/${cfg.cacheRel}";

  runtimeBins =
    [cfg.nodePackage]
    ++ cfg.extraPackages;

  serverWrappers =
    lib.mapAttrsToList (
      name: srv:
        pkgs.writeShellApplication {
          name = "mcp-${name}";
          runtimeInputs = runtimeBins ++ srv.extraPackages;
          text = ''
            export NPM_CONFIG_PREFIX="${prefixDir}"
            export NPM_CONFIG_CACHE="${cacheDir}"
            export NODE_OPTIONS="''${NODE_OPTIONS:---max-old-space-size=${toString cfg.maxOldSpaceMb}}"
            mkdir -p "$NPM_CONFIG_PREFIX/bin" "$NPM_CONFIG_CACHE"
            ${lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") srv.env)}
            exec ${
              if srv.command != null
              then srv.command
              else "${cfg.nodePackage}/bin/npx --yes ${lib.escapeShellArg srv.npmPackage}"
            } ${lib.escapeShellArgs srv.args} "$@"
          '';
        }
    )
    cfg.servers;

  manifestJson = builtins.toJSON {
    node = "${cfg.nodePackage}/bin/node";
    npx = "${cfg.nodePackage}/bin/npx";
    prefix = prefixDir;
    cache = cacheDir;
    mcpServers =
      lib.mapAttrs (name: srv: {
        command = "mcp-${name}";
        args = [];
        inherit (srv) env;
      })
      cfg.servers;
  };
in {
  options.programs.agentNodeMcp = {
    enable = lib.mkEnableOption "declarative Node/MCP runtime and writable npm prefix for agents";

    nodePackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.nodejs;
      description = "Pinned Node.js package providing node, npm, and npx.";
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      description = "Extra runtime packages exposed alongside Node for MCP servers.";
    };

    prefixRel = lib.mkOption {
      type = lib.types.str;
      default = ".local/share/agent-mcp/npm";
      description = "Home-relative writable npm global prefix for agent-installed MCP servers.";
    };

    cacheRel = lib.mkOption {
      type = lib.types.str;
      default = ".cache/agent-mcp/npm";
      description = "Home-relative npm/npx cache directory.";
    };

    maxOldSpaceMb = lib.mkOption {
      type = lib.types.ints.positive;
      default = 512;
      description = "Default V8 heap cap (MB) for Node MCP wrappers.";
    };

    servers = lib.mkOption {
      default = {};
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          npmPackage = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Pinned npm package spec (e.g. @modelcontextprotocol/server-filesystem@0.6.2).";
          };
          command = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Optional direct binary command instead of npx.";
          };
          args = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
          };
          env = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = {};
          };
          extraPackages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [];
          };
        };
      });
    };

    runtimePath = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = lib.concatStringsSep ":" ([
          "${prefixDir}/bin"
        ]
        ++ map (p: "${p}/bin") runtimeBins);
    };

    runtimeEnv = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = [
        "NPM_CONFIG_PREFIX=${prefixDir}"
        "NPM_CONFIG_CACHE=${cacheDir}"
        "NODE_OPTIONS=--max-old-space-size=${toString cfg.maxOldSpaceMb}"
      ];
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = runtimeBins ++ serverWrappers;

    home.sessionVariables = {
      NPM_CONFIG_PREFIX = prefixDir;
      NPM_CONFIG_CACHE = cacheDir;
    };

    home.sessionPath = ["${prefixDir}/bin"];

    xdg.configFile."agent-mcp/servers.json".text = manifestJson;

    home.activation.agentNodeMcpDirs = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run mkdir -p ${lib.escapeShellArg "${prefixDir}/bin"} ${lib.escapeShellArg cacheDir}
    '';
  };
}

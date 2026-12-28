# LLM and Decision Model Router Service Module
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.llm-decision-router;

  routerPkg = pkgs.buildGoModule {
    pname = "llm-decision-router";
    version = "0.1.0";
    src = ./llm-decision-router;
    vendorHash = null;
    env.CGO_ENABLED = 0;
    doCheck = true;
    checkFlags = ["-timeout=120s"];
  };
in {
  options.services.llm-decision-router = {
    enable = lib.mkEnableOption "LLM & Decision Model Router for SubZeroClaw and fleet agents";

    package = lib.mkOption {
      type = lib.types.package;
      default = routerPkg;
      description = "The router binary package.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "TCP port to listen on.";
    };

    bind = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "IP address to bind the router to.";
    };

    llmUpstream = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:8085";
      description = "Upstream base URL for generative chat completions. Strata serves :8085 on eisen; llama-swap :8080 has been dormant since 2026-10-21, so a default of :8080 pointed the chat lane at a dead port.";
    };

    typesafeEndpoint = lib.mkOption {
      type = lib.types.str;
      default = "https://api.typesafe.ai/v1/systemone";
      description = "TypeSafe Jev System One cloud endpoint.";
    };

    layaEndpoint = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:8090/v1/systemone";
      description = "Local Laya decision model endpoint.";
    };

    defaultDecisionModel = lib.mkOption {
      type = lib.types.str;
      default = "jev-latest";
      description = "Default model identifier sent to TypeSafe Jev if unspecified.";
    };

    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = "qwen3.6-35b-a3b";
      description = "Default generative model for chat completions when the request omits a model or uses a policy: prefix. SubZeroClaw follows this default.";
    };

    fallbackToLocal = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Fallback to local Laya on TypeSafe network error or failure.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.llm-decision-router = {
      unitConfig.X-Fleet-Role = "daemon";
      description = "LLM & Decision Model Router for SubZeroClaw";
      after = [
        "network.target"
        "llama-swap.service"
        "laya-serve.service"
      ];
      wants = [
        "llama-swap.service"
        # Deliberately NOT laya-serve: wanting it would start Laya at boot
        # and defeat on-demand. The router falls back to Laya via the socket
        # when TypeSafe is unreachable; a request through it activates Laya.
      ];
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${cfg.package}/bin/llm-decision-router";
        Restart = "always";
        RestartSec = 3;
        DynamicUser = true;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        MemoryDenyWriteExecute = true;
        Environment = [
          "PORT=${toString cfg.port}"
          "BIND=${cfg.bind}"
          "LLM_UPSTREAM=${cfg.llmUpstream}"
          "TYPESAFE_ENDPOINT=${cfg.typesafeEndpoint}"
          "LAYA_ENDPOINT=${cfg.layaEndpoint}"
          "DEFAULT_DECISION_MODEL=${cfg.defaultDecisionModel}"
          "DEFAULT_MODEL=${cfg.defaultModel}"
          "FALLBACK_TO_LOCAL=${
            if cfg.fallbackToLocal
            then "true"
            else "false"
          }"
        ];
      };
    };
  };
}

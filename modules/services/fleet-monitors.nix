# Fleet monitors as code (HC-6).
{
  config,
  lib,
  pkgs,
  user,
  ...
}: let
  cfg = config.services.fleetMonitors;

  # Go stdlib only: the HTTP route and a hand-rolled RFC 6455 client in
  # `./fleet-alert-bridge` pull no third-party module. The Python it replaced
  # carried `websockets` for one text frame per alert.
  alertBridge = pkgs.buildGoModule {
    pname = "fleet-alert-bridge";
    version = "0.1.0";
    src = ./fleet-alert-bridge;
    vendorHash = null;
    env.CGO_ENABLED = 0;
    meta = {
      description = "Gatus custom alert to SimpleX #Fleet message bridge";
      mainProgram = "fleet-alert-bridge";
    };
  };

  orElse = value: fallback:
    if value != null
    then value
    else fallback;

  # gatus requires at least one condition per endpoint. If none are specified,
  # supply type-appropriate defaults based on the URL scheme.
  defaultConditions = url:
    if lib.any (prefix: lib.hasPrefix prefix url) ["tcp://" "icmp://"]
    then ["[CONNECTED] == true"]
    else ["[STATUS] < 400"];

  toEndpoint = e:
    {
      inherit (e) name url;
      interval = orElse e.interval cfg.interval;
      conditions = orElse e.conditions (defaultConditions e.url);
      alerts = orElse e.alerts [
        {
          type = "custom";
          failure-threshold = 3;
          description = "Health check failed (3 consecutive failures)";
          send-on-resolved = true;
        }
      ];
    }
    // lib.filterAttrs (_: v: v != null) {
      inherit (e) group headers dns;
    };
in {
  options.services.fleetMonitors = {
    enable = lib.mkEnableOption "config-declared fleet monitors (gatus backend)";

    gatus.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run the gatus backend and this host's `endpoints` here. False keeps the
        alert sink (`alerting`) and nothing else: the shape for a host whose
        checks moved to a peer that posts its alerts back to this one. That
        peer is the only host with an identity behind the SimpleX bridge.
      '';
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Address the monitor UI binds. Loopback by default — reach it through nginx.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8181;
      description = ''
        Port for the monitor UI. Deliberately not `8080`: Pi-hole's web UI already
        owns that on frieren.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Open {option}`port` on the firewall. Leave false and proxy it: the backend
        binds loopback, so an opened hole would be unusable (REDUNDANT).
      '';
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "60s";
      description = "Default probe interval for endpoints that do not set their own.";
    };

    alerting = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable Gatus alerting dispatch (custom webhook bridge to SimpleX).";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 5226;
        description = "Port for the fleet monitoring alert bridge.";
      };

      address = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = ''
          Address the bridge binds. Loopback keeps it to this host's own gatus;
          `"0.0.0.0"` makes it a sink a peer's gatus can post to, which is only
          safe when the firewall scopes the port (frieren's exposure registry
          opens 5226 on tailscale0 and nowhere else).
        '';
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Where this host's gatus posts alerts. null is the local bridge
          (`http://127.0.0.1:<port>/alert`); a peer's bridge is set by URL, so a
          host with checks but no SimpleX identity still delivers.
        '';
      };
    };

    endpoints = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Display name of the monitor.";
          };
          url = lib.mkOption {
            type = lib.types.str;
            description = ''
              Target. The URL scheme selects the probe type: `http(s)://` a request,
              `tcp://host:port` a connect, `dns://`, `icmp://host`.
            '';
          };
          enabled = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Include this monitor.";
          };
          group = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Group heading in the UI.";
          };
          interval = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Override {option}`interval` for this monitor.";
          };
          conditions = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            description = ''
              gatus conditions (e.g. `["[STATUS] < 400"]`). null lets gatus apply the
              default for the endpoint type.
            '';
          };
          alerts = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.attrs);
            default = null;
            description = "Optional custom alerts for this endpoint.";
          };
          headers = lib.mkOption {
            type = lib.types.nullOr (lib.types.attrsOf lib.types.str);
            default = null;
            description = "Optional HTTP request headers for the probe.";
          };
          dns = lib.mkOption {
            type = lib.types.nullOr (lib.types.submodule {
              options = {
                query-name = lib.mkOption {
                  type = lib.types.str;
                  description = "Name a `dns://` endpoint asks the resolver for.";
                };
                query-type = lib.mkOption {
                  type = lib.types.str;
                  default = "A";
                  description = "Record type for the query.";
                };
              };
            });
            default = null;
            description = "Required for `dns://` endpoints: the query the resolver must answer.";
          };
        };
      });
      default = [];
      description = ''
        The monitors. Living here is the point of the module: the definition is
        reviewable, diffable state rather than rows in an application database.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # One monitor backend per host. gatus is the fleet's; an uptime-kuma beside
    # it is a second dashboard nobody configured (zero monitors on frieren until
    # 2026-11-04 and on delphi until 2026-11-26). The gate is the assertion, not
    # the comment: a host that turns both on fails its own evaluation.
    assertions = [
      {
        assertion = !config.services.uptime-kuma.enable;
        message = "services.fleetMonitors and services.uptime-kuma are two monitor backends on one host; the fleet keeps gatus, and uptime-kuma was retired for having zero monitors (docs/service-offload.md).";
      }
    ];

    services.gatus = lib.mkIf cfg.gatus.enable {
      enable = true;
      inherit (cfg) openFirewall;
      settings = {
        web = {
          inherit (cfg) address port;
        };
        alerting = lib.mkIf cfg.alerting.enable {
          custom = {
            url = orElse cfg.alerting.url "http://127.0.0.1:${toString cfg.alerting.port}/alert";
            method = "POST";
            body = "{\"endpoint\": \"[ENDPOINT_NAME]\", \"group\": \"[ENDPOINT_GROUP]\", \"description\": \"[ALERT_DESCRIPTION]\"}";
          };
        };
        endpoints = map toEndpoint (lib.filter (e: e.enabled) cfg.endpoints);
      };
    };

    systemd.user.services.fleet-alert-bridge = lib.mkIf cfg.alerting.enable {
      description = "Gatus to SimpleX Fleet Alert Bridge";
      after = ["network.target"];
      wantedBy = ["default.target"];
      unitConfig = {
        ConditionUser = user.name;
      };
      serviceConfig = {
        ExecStart = "${alertBridge}/bin/fleet-alert-bridge --addr ${cfg.alerting.address} --port ${toString cfg.alerting.port}";
        Restart = "on-failure";
        RestartSec = "5s";
      };
    };
  };
}

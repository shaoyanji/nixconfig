{
  config,
  lib,
  ...
}: let
  cfg = config.fleet.edge;
  rows = config.fleet.exposure |> lib.filterAttrs (_: r: r.enable);
  rowNames = rows |> builtins.attrNames;

  tailnetUrl = r: "http://${cfg.tailnetHost}${r.path}/";

  proxyExtra = r:
    ''
      proxy_http_version 1.1;
      proxy_set_header Upgrade $http_upgrade;
      proxy_set_header Connection "upgrade";
      proxy_buffering off;
    ''
    + lib.optionalString (r.readTimeout != null) "proxy_read_timeout ${r.readTimeout};\n"
    + lib.optionalString (r.maxBody != null) "client_max_body_size ${r.maxBody};\n";

  gated = r: lib.optionalString (r.audience == "tailnet") cfg.gate;

  proxyLocations = r: {
    "${r.path}/" = {
      proxyPass = "http://${r.guest}:${toString r.port}${r.path}/";
      extraConfig = gated r + proxyExtra r;
    };
    "= ${r.path}".extraConfig = gated r + "return 301 ${r.path}/;";
  };

  redirectLocations = r: {
    "${r.path}/".extraConfig = "return 302 ${tailnetUrl r};";
    "= ${r.path}".extraConfig = "return 302 ${tailnetUrl r};";
  };

  httpRows = rows |> lib.filterAttrs (_: r: r.transport == "http");

  tailnetLocations =
    httpRows
    |> lib.mapAttrsToList (_: proxyLocations)
    |> lib.foldl' (a: b: a // b) {};

  publicLocations =
    httpRows
    |> lib.mapAttrsToList (_: r:
      if r.audience == "tailnet"
      then redirectLocations r
      else proxyLocations r)
    |> lib.foldl' (a: b: a // b) {};

  cardOf = name: r: {
    inherit name;
    inherit (r) title description audience;
    url = tailnetUrl r;
  };

  docsRowOf = name: r: "| `${name}` | `${r.path}/` | ${r.transport} | ${r.audience} | ${r.guest}:${toString r.port} |";

  verifyOf = name: r: {
    inherit name;
    inherit (r) audience transport path;
    probe = "${r.path}/";
    expect =
      if r.audience == "tailnet"
      then {
        publicHost = 302;
        spoofedHost = 403;
        tailnet = "2xx";
      }
      else {
        publicHost = "2xx";
        spoofedHost = "2xx";
        tailnet = "2xx";
      };
  };

  rowType = lib.types.submodule {
    options = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Compile this row. A disabled row emits nothing.";
      };
      guest = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Address of the tenant, reachable from the edge host. Required when the row is enabled.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        description = "Tenant port the edge forwards to.";
      };
      transport = lib.mkOption {
        type = lib.types.enum ["http" "ssh"];
        default = "http";
        description = "`http` compiles in v1. `ssh` is typed and refused by an assertion until the hop artifacts are wired.";
      };
      path = lib.mkOption {
        type = lib.types.strMatching "/[a-z0-9_/-]*[a-z0-9_-]";
        description = "Location prefix on both vhosts, with a leading slash and no trailing slash.";
      };
      audience = lib.mkOption {
        type = lib.types.enum ["tailnet" "public" "cert-only"];
        description = ''
          Who may reach the row. `tailnet` gates the tailnet vhost and redirects the public one.
          `public` proxies on both without a gate. `cert-only` is typed and refused for `http`.
        '';
      };
      title = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Card title for data/services.json.";
      };
      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Card description for data/services.json.";
      };
      readTimeout = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "nginx `proxy_read_timeout` for the row.";
      };
      maxBody = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "nginx `client_max_body_size` for the row.";
      };
    };
  };
in {
  options.fleet.exposure = lib.mkOption {
    type = lib.types.attrsOf rowType;
    default = {};
    description = "Public-edge registry: one row per tenant, keyed by a stable name.";
  };

  options.fleet.edge = {
    tailnetHost = lib.mkOption {
      type = lib.types.str;
      description = "Tailnet name that a public client is redirected to.";
    };
    gate = lib.mkOption {
      type = lib.types.lines;
      description = "nginx allow/deny lines that make a location tailnet-only.";
    };
    compiled = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      default = {
        locations = {
          tailnet = tailnetLocations;
          public = publicLocations;
        };
        cards = lib.mapAttrsToList cardOf rows;
        docsRows = lib.mapAttrsToList docsRowOf rows;
        verify = lib.mapAttrsToList verifyOf rows;
      };
      description = "Artifacts derived from the enabled rows. Read by the edge host's nginx and by the planned edge verify task.";
    };
  };

  config.assertions =
    (
      rows
      |> lib.mapAttrsToList (name: r: [
        {
          assertion = r.guest != null && r.guest != "";
          message = "fleet.exposure.${name}: an enabled row needs `guest`.";
        }
        {
          assertion = r.transport == "http";
          message = "fleet.exposure.${name}: transport `${r.transport}` is not wired in v1 (socket unit, Match block and principals file are listed as unwired in docs/specs/exp-124-public-edge/design.md).";
        }
        {
          assertion = r.audience != "cert-only";
          message = "fleet.exposure.${name}: audience `cert-only` has no http compilation in v1.";
        }
      ])
      |> lib.flatten
    )
    ++ [
      {
        assertion = (rowNames |> map (n: rows.${n}.path) |> lib.unique |> builtins.length) == builtins.length rowNames;
        message = "fleet.exposure: two enabled rows share a path.";
      }
    ];
}

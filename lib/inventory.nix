# Fleet inventory: schema + compiler for `inventory.toml`.
# The field map a reader edits against: docs/inventory-schema.md; the served page docs/fleet-inventory.md.
{
  lib,
  src ? ../inventory.toml,
}: let
  inherit (lib) mkOption types;

  raw = src |> builtins.readFile |> builtins.fromTOML;

  # Shorthands: every field is optional with an empty default, so a host only
  # states what it knows and the compiled record is uniform.
  str = default:
    mkOption {
      type = types.str;
      inherit default;
    };
  bool = default:
    mkOption {
      type = types.bool;
      inherit default;
    };
  strs = mkOption {
    type = types.listOf types.str;
    default = [];
  };

  serviceModule = {
    options = {
      name = str "";
      port = mkOption {
        type = types.nullOr types.port;
        default = null;
      };
      note = str "";
    };
  };

  hardwareModule = {
    options = {
      model = str "";
      cpu = str "";
      gpu = str "";
      ram = str "";
      display = str "";
      battery = str "";
      storage_type = str "";
      storage_layout = str "";
    };
  };

  # A tailnet endpoint a reader can click. The host part is derived from
  # `tailscale_hostname` + `tailnet_domain`, so a link never retypes a name, and
  # `port` is the fact: `modules/services/service-portal.nix` asserts that every
  # port named here is a mount on that host, which is what stops this list
  # advertising a port nothing serves.
  linkModule = {
    options = {
      label = str "";
      port = mkOption {type = types.port;};
      scheme = mkOption {
        type = types.enum ["http" "https"];
        default = "https";
      };
      path = str "";
      note = str "";
    };
  };

  unmanagedDeviceModule = {
    options = {
      name = str "";
      ip = str "";
      tags = strs;
      note = str "";
    };
  };

  tailnetModule = {
    options = {
      unmanaged = mkOption {
        type = types.listOf (types.submodule unmanagedDeviceModule);
        default = [];
      };
    };
  };

  networkModule = {
    options = {
      lan_ip = str "";
      # The NIC's address, consumed by `infra:wol:*`. Declared HERE first: the
      # schema is what makes a field real. `types.submodule` has no freeform
      # passthrough, so a `mac =` row in the TOML without this option is an eval
      # error ("The option `hosts.<h>.network.mac' does not exist") — the TOML is
      # the reflected data, this file is the truth about its shape.
      mac = str "";
      power_policy = mkOption {
        type = types.enum ["allow" "confirm_required" "deny"];
        default = "allow";
      };
      tailscale_ip = str "";
      domain = str "";
      nat_ip = str "";
      nat_ssh_port = mkOption {
        type = types.nullOr types.port;
        default = null;
      };
      ssh_alias = str "";
      external_id = str "";
      tailscale_hostname = str "";
      tailscale_tags = strs;
      # The fleet's tailnet suffix, declared only by hosts that publish links.
      tailnet_domain = str "";
      gemini_url = str "";
      gopher_url = str "";
      tailscale = bool false;
      links = mkOption {
        type = types.listOf (types.submodule linkModule);
        default = [];
      };
    };
  };

  softwareModule = {
    options = {
      module_chain = str "";
      impermanence = bool false;
      key_services = strs;
      services = mkOption {
        type = types.listOf (types.submodule serviceModule);
        default = [];
      };
      traits = strs;
    };
  };

  personaModule = {
    options = {
      title = str "";
      system_prompt_hint = str "";
      compute_tier = str "";
      allowed_tasks = strs;
      constraints = strs;
    };
  };

  hostModule = {name, ...}: {
    options = {
      # Defaults to the attribute key, so `[hosts.fern]` needs no `hostname`.
      hostname = str name;
      kind = mkOption {type = types.enum ["nixos" "darwin" "home" "external"];};
      arch = mkOption {type = types.str;};
      status = mkOption {type = types.enum ["active" "preserved" "wip"];};
      status_detail = str "";
      role = str "";
      category = str "";
      desktop_environment = str "";
      users = strs;
      # "Produced by this flake." Implied false for `kind = "external"`; set
      # false explicitly for a real host deliberately outside the flake
      # (netbook: pinned 25.11 channel, applied by remote fleet ops). This
      # replaces the prose note that used to carry the same fact.
      flake = bool true;
      managed = bool false;
      # Host (by hostname) allowed to build and deploy this one. Declared because
      # a cross-architecture host has exactly one builder in this fleet, and the
      # keeper refuses to run where it is not the declared one.
      builder = str "";
      ci = bool true;
      # Declared only where it adds information; `derived.isNix` is the truth
      # and any declared value must AGREE with it or it is reported in `issues`.
      is_nix = mkOption {
        type = types.nullOr types.bool;
        default = null;
      };
      system_type = str "";
      # Free-form operational commentary. This is the home for what used to be
      # long Nix comments: it is compiled, searchable and shipped in the feed.
      notes = strs;
      hardware = mkOption {
        type = types.submodule hardwareModule;
        default = {};
      };
      network = mkOption {
        type = types.submodule networkModule;
        default = {};
      };
      software = mkOption {
        type = types.submodule softwareModule;
        default = {};
      };
      persona = mkOption {
        type = types.submodule personaModule;
        default = {};
      };
    };
  };

  # A repository that belongs to the same person as the fleet but not to this
  # tree: a site or profile whose code, CI and authoring method live in its own
  # repo. Registered so "what else is ours" has one answer (`nix eval
  # .#inventory.repos`) instead of a prose list that goes stale — and NOT a
  # device: nothing here enters `derived`, the fleet catalog's host tables, or
  # any deploy/warm path.
  repoModule = {
    options = {
      url = str "";
      default_branch = str "";
      status = mkOption {type = types.enum ["active" "legacy" "archived"];};
      # Where a push ends up, and the workflow that does it ("" = no CI).
      deploy = str "";
      ci = str "";
      # How content is written, which is the part that differs per repo.
      authoring = str "";
      # A checkout held on the fleet, when one exists; "" when the repo is only
      # cloned on demand.
      local_path = str "";
      notes = strs;
    };
  };

  paneWindowModule = {
    options = {
      window = mkOption {type = types.int;};
      name = mkOption {type = types.str;};
      agent = str "";
      host = str "";
      via = str "";
      alias = str "";
      alias_port = mkOption {
        type = types.nullOr types.int;
        default = null;
      };
      remote_window = mkOption {
        type = types.nullOr types.int;
        default = null;
      };
      session = str "";
      dir = str "";
      command = mkOption {type = types.str;};
      absent = mkOption {
        type = types.bool;
        default = false;
      };
      absent_reason = str "";
      metered = str "";
      note = str "";
      why = str "";
    };
  };

  panesModule = {
    options = {
      host = str "";
      session = str "";
      workdir = str "";
      windows = mkOption {
        type = types.listOf (types.submodule paneWindowModule);
        default = [];
      };
    };
  };

  metadataModule = {
    options = {
      title = str "";
      description = str "";
      version = str "";
      canonical_repo = str "";
      # Declared copies. These are derived facts; `issues` reports any host
      # addition that was not reflected here, so the file cannot drift.
      total_devices = mkOption {
        type = types.int;
        default = 0;
      };
      active_nix_devices = mkOption {
        type = types.int;
        default = 0;
      };
      active_external_devices = mkOption {
        type = types.int;
        default = 0;
      };
      wip_devices = mkOption {
        type = types.int;
        default = 0;
      };
      preserved_devices = mkOption {
        type = types.int;
        default = 0;
      };
    };
  };

  # Type errors (unknown keys, wrong types) surface here, when `config` is
  # forced — which every consumer does.
  evaluated = lib.evalModules {
    modules = [
      {
        options = {
          metadata = mkOption {type = types.submodule metadataModule;};
          hosts = mkOption {type = types.attrsOf (types.submodule hostModule);};
          repos = mkOption {
            type = types.attrsOf (types.submodule repoModule);
            default = {};
          };
          panes = mkOption {
            type = types.submodule panesModule;
            default = {};
          };
          tailnet = mkOption {
            type = types.submodule tailnetModule;
            default = {};
          };
        };
        config = {
          metadata = raw.metadata or {};
          hosts = raw.hosts or {};
          repos = raw.repos or {};
          panes = raw.panes or {};
          tailnet = raw.tailnet or {};
        };
      }
    ];
  };

  # `url` is built here, once: a renderer prints `link.url` and must not
  # reassemble the string, because two formats for one address is how a link
  # starts pointing at a host that never existed.
  withLinkUrls = host: let
    net = host.network;
    hasName = net.tailscale_hostname != "" && net.tailnet_domain != "";
  in
    host
    // {
      network =
        net
        // {
          links =
            net.links
            |> map (
              l:
                l
                // {
                  url =
                    if hasName
                    then "${l.scheme}://${net.tailscale_hostname}.${net.tailnet_domain}:${toString l.port}${l.path}"
                    else null;
                }
            );
        };
    };

  hosts = evaluated.config.hosts |> builtins.mapAttrs (_: withLinkUrls);
  metadata = evaluated.config.metadata;
  repos = evaluated.config.repos;

  # Contract: scripts/task/panes-rebuild.sh, docs/inventory-schema.md.
  addressClaims =
    hosts
    |> builtins.attrNames
    |> lib.concatMap (name: let
      net = hosts.${name}.network;
      natPort =
        if net.nat_ssh_port == null
        then 22
        else net.nat_ssh_port;
    in
      lib.optional (net.tailscale_ip != "") {
        address = net.tailscale_ip;
        host = name;
      }
      ++ lib.optional (net.lan_ip != "") {
        address = net.lan_ip;
        host = name;
      }
      ++ lib.optional (net.nat_ip != "") {
        address = "${net.nat_ip}:${toString natPort}";
        host = name;
      });
  hostsClaiming = addr: addressClaims |> builtins.filter (c: c.address == addr) |> builtins.catAttrs "host";

  withPaneTransport = win: let
    host = win.host;
    h =
      hosts.${host}
      or (throw "panes: window ${toString win.window} ('${win.name}') names host '${host}', which inventory.toml does not carry");
    net = h.network;
    local = host != "" && host == panesRaw.host;
    user =
      if host == "" || h.users == []
      then "devji"
      else builtins.head h.users;
    natPort =
      if host == "" || net.nat_ssh_port == null
      then 22
      else net.nat_ssh_port;
    candidates =
      if host == "" || local
      then []
      else
        lib.optional (net.tailscale_ip != "") {
          address = net.tailscale_ip;
          port = 0;
        }
        ++ lib.optional (net.lan_ip != "") {
          address = net.lan_ip;
          port = 0;
        }
        ++ lib.optional (net.nat_ip != "") {
          address = "${net.nat_ip}:${toString natPort}";
          port = natPort;
        };
    unique = candidates |> builtins.filter (c: hostsClaiming c.address == [host]);
    chosen =
      if unique == []
      then null
      else builtins.head unique;
    directWhy =
      if candidates == []
      then "'${host}' declares no reachable address (no tailscale_ip, lan_ip or nat_ip), so only a forward reaches it"
      else
        "every address of '${host}' is also claimed by another host ("
        + (candidates
          |> map (c: "${c.address} = ${builtins.concatStringsSep "/" (hostsClaiming c.address)}")
          |> builtins.concatStringsSep ", ")
        + ")";

    jump = win.via;
    jumpRow =
      if jump == ""
      then null
      else hosts.${jump}
        or (throw "panes: window ${toString win.window} ('${win.name}') names jump host '${jump}', which inventory.toml does not carry");
    jumpNet =
      if jumpRow == null
      then null
      else jumpRow.network;
    jumpPort =
      if jumpNet == null || jumpNet.nat_ssh_port == null
      then 22
      else jumpNet.nat_ssh_port;
    jumpCandidates =
      if jumpRow == null
      then []
      else
        lib.optional (jumpNet.tailscale_ip != "") {
          address = jumpNet.tailscale_ip;
          port = 0;
        }
        ++ lib.optional (jumpNet.lan_ip != "") {
          address = jumpNet.lan_ip;
          port = 0;
        }
        ++ lib.optional (jumpNet.nat_ip != "") {
          address = "${jumpNet.nat_ip}:${toString jumpPort}";
          port = jumpPort;
        };
    jumpUnique =
      jumpCandidates
      |> builtins.filter (c: hostsClaiming c.address == [jump]);
    jumpChosen =
      if jumpUnique == []
      then null
      else builtins.head jumpUnique;
    jumpUser =
      if jumpRow == null || jumpRow.users == []
      then "devji"
      else builtins.head jumpRow.users;
    aliasPort =
      if win.alias_port == null
      then 0
      else win.alias_port;
    problem =
      if local
      then ""
      else if jump != ""
      then
        (
          if jumpChosen == null
          then "'${jump}' carries the forward for this window but declares no reachable address of its own"
          else ""
        )
        + (
          if win.alias == ""
          then
            (
              if jumpChosen == null
              then "; "
              else ""
            )
            + "window names jump '${jump}' but no alias to reach on it"
          else ""
        )
      else if host == ""
      then
        "no roster host names this lane"
        + (
          if win.why != ""
          then ": ${win.why}"
          else ""
        )
      else if chosen == null
      then directWhy
      else "";
  in
    win
    // {
      inherit host user local jump;
      # Identity vs roster key: docs/inventory-schema.md `[panes]`
      hostname = h.hostname;
      dir =
        if win.dir != ""
        then win.dir
        else panesRaw.workdir;
      unproven = problem != "";
      because = problem;
      absent = win.absent;
      absent_reason = win.absent_reason;
      metered = win.metered;
      status =
        if win.absent
        then "absent"
        else if local
        then "local"
        else if problem != ""
        then "unproven"
        else "ssh";
      port =
        if local || problem != ""
        then 0
        else if jump != ""
        then aliasPort
        else chosen.port;
      via_port =
        if jump != "" && problem == ""
        then jumpChosen.port
        else 0;
      ssh =
        if problem != "" || local
        then ""
        else if jump != ""
        then "${jumpUser}@${jumpChosen.address}"
        else "${user}@${chosen.address}";
      ssh_remote =
        if jump != "" && problem == ""
        then "${user}@${win.alias}"
        else "";
      target =
        if local
        then "${panesRaw.host} (local)"
        else if problem != ""
        then "unproven"
        else if jump != ""
        then "${jump} → ${user}@${win.alias}"
        else "${user}@${chosen.address}";
    };

  panesRaw = evaluated.config.panes;
  panes = {
    inherit (panesRaw) host session workdir;
    windows = panesRaw.windows |> map withPaneTransport;
  };

  paneIndexes = panesRaw.windows |> builtins.catAttrs "window";
  paneIssues =
    lib.optional (panesRaw.session == "") "panes: session is empty, so there is no session to rebuild"
    ++ lib.optional (panesRaw.host != "" && !(hosts ? ${panesRaw.host}))
    "panes.host names '${panesRaw.host}', which inventory.toml does not carry"
    ++ lib.optional (paneIndexes != lib.unique paneIndexes) "panes: duplicate window index"
    ++ (panesRaw.windows
      |> lib.concatMap (w:
        lib.optional (w.name == "" || w.command == "")
        "panes: window ${toString w.window} has an empty name or command"
        ++ lib.optional (w.host == "" && w.why == "")
        "panes: window ${toString w.window} names no host and no `why`, so nothing records which box it is"
        ++ lib.optional (w.absent && w.absent_reason == "")
        "panes: window ${toString w.window} is absent but records no `absent_reason`, so nothing says why the lane cannot run"
        ++ lib.optional (!w.absent && (w.absent_reason != "" || w.metered != ""))
        "panes: window ${toString w.window} records an absent reason or a metering block but is not `absent` — the lane would attach and nothing would read it"));

  # The cache decision, compiled from the same `category` the hosts carry. It is
  # exposed here so that `global.nix`, `activate-host.sh` and `warm-host.sh` read
  # ONE answer instead of each re-deriving it — the bug that gated a cloud host on
  # a LAN cache it cannot reach.
  cachePolicy = import ./cache-policy.nix {inherit lib;};
  names = hosts |> builtins.attrNames;

  isNixHost = host: host.kind != "external";

  nixHosts = hosts |> lib.filterAttrs (_: isNixHost);
  externalHosts = hosts |> lib.filterAttrs (_: host: !isNixHost host);

  count = pred: hosts |> lib.attrValues |> lib.count pred;

  # The single source of truth for fleet size and composition.
  derived = {
    total = lib.length names;
    active = count (h: h.status == "active");
    activeNix = count (h: h.status == "active" && isNixHost h);
    activeExternal = count (h: h.status == "active" && !isNixHost h);
    wip = count (h: h.status == "wip");
    preserved = count (h: h.status == "preserved");
    nix = nixHosts |> builtins.attrNames |> lib.length;
    external = externalHosts |> builtins.attrNames |> lib.length;
  };

  declaredCounts = {
    total_devices = derived.total;
    active_nix_devices = derived.activeNix;
    active_external_devices = derived.activeExternal;
    wip_devices = derived.wip;
    preserved_devices = derived.preserved;
  };

  # Every way inventory.toml can disagree with itself. Empty = clean; check
  # `checks.<system>.inventory-schema` turns a non-empty list into a failure.
  # `flatten`, not `concatLists`: each `mapAttrsToList` yields a list OF lists of
  # `lib.optional` results, so a single `concatLists` would leave `[ ]` elements
  # behind and `ok` would be false with no real problem.
  issues = lib.flatten [
    (lib.mapAttrsToList
      (key: expected:
        lib.optional (metadata.${key} != expected)
        "metadata.${key} declares ${toString metadata.${key}} but inventory.toml now derives ${toString expected}; run `task dev:inventory:counts`")
      declaredCounts)
    (lib.mapAttrsToList
      (name: host:
        lib.optional
        (host.is_nix != null && host.is_nix != isNixHost host)
        "hosts.${name}: is_nix = ${lib.boolToString host.is_nix} contradicts kind = ${host.kind}")
      hosts)
    (lib.mapAttrsToList
      (name: host:
        lib.optional
        (host.system_type == "non-nix" && isNixHost host)
        "hosts.${name}: system_type = non-nix contradicts kind = ${host.kind}")
      hosts)
    (lib.mapAttrsToList
      (name: host:
        lib.optional
        (host.status == "active" && host.kind == "external" && host.managed)
        "hosts.${name}: a non-Nix device cannot be `managed` (managed = fleet deploy/warm rotation)")
      hosts)
    (lib.mapAttrsToList
      (name: host: let
        net = host.network;
        badTags = net.tailscale_tags |> builtins.filter (t: !(lib.hasPrefix "tag:" t));
      in
        lib.optional (net.tailscale_tags != [] && !net.tailscale)
        "hosts.${name}: network.tailscale_tags is set but network.tailscale is false"
        ++ lib.optional (badTags != [])
        "hosts.${name}: network.tailscale_tags entries must start with tag: (${builtins.concatStringsSep ", " badTags})")
      hosts)
    (let
      rows = evaluated.config.tailnet.unmanaged;
      rowNames = rows |> builtins.catAttrs "name";
    in
      lib.optional (builtins.any (r: r.name == "" || r.ip == "") rows)
      "tailnet.unmanaged: every row needs a name and an ip"
      ++ lib.optional (rowNames != lib.unique rowNames)
      "tailnet.unmanaged: duplicate device name")
    (lib.mapAttrsToList
      (name: host: let
        svcs = host.software.services;
        names = svcs |> builtins.catAttrs "name";
        ports = svcs |> builtins.filter (s: s.port != null) |> builtins.catAttrs "port";
      in
        lib.optional (builtins.any (s: s.name == "") svcs)
        "hosts.${name}: a software.services entry has an empty name"
        ++ lib.optional (names != lib.unique names)
        "hosts.${name}: duplicate service name in software.services"
        ++ lib.optional (ports != lib.unique ports)
        "hosts.${name}: duplicate service port in software.services")
      hosts)
    paneIssues
  ];

  tailnet = evaluated.config.tailnet;

  compiled = {
    metadata = metadata // declaredCounts;
    inherit hosts derived repos panes tailnet;
  };
in
  compiled
  // {
    inherit
      names
      nixHosts
      externalHosts
      repos
      derived
      issues
      tailnet
      ;
    # True when the file is internally consistent. Checks assert this.
    ok = issues == [];
    # Every Nix-kind host the flake is expected to build. The coverage check
    # compares this against the flake's own output set.
    flakeHosts = hosts |> lib.filterAttrs (_: h: isNixHost h && h.flake);
    # Per-host lookup that fails loudly rather than returning null.
    host = name: hosts.${name} or (throw "inventory: no such host '${name}' in ${toString src}");
    # `.#inventory.cache.<host>`: substituters, trusted keys, where it is warmed
    # and which stores a deploy may pull from. Scripts read this instead of
    # branching on `category` themselves.
    cache = cachePolicy.forHosts hosts;
    # The compiled registry as typed data. `artifacts.inventory-json` serializes
    # it at the edge; this file never carries a JSON string, so a consumer that
    # wants JSON asks for it and the format check happens where the bytes are made.
    inherit compiled;
  }

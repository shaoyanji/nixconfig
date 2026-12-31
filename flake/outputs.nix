# flake/outputs.nix — the projection of every host by kind.
# The architecture it implements: note arch-shape; the map a reader starts from: AGENTS.md.
{
  inputs,
  self,
  nixpkgs,
}: let
  inherit (nixpkgs) lib;

  # --- assembly primitives ---------------------------------------------------
  # These four were separate files (systems/pkgs-for/host-projection + one per host kind), each a
  # dozen lines with exactly one consumer: this file. A file whose whole body is wiring between one
  # node and another is not a module, it is a hop — and a hop is what makes a grep lie about what
  # exists. Systems, overlays and the package set live in flake/systems.nix because `flake.nix` needs
  # them too: flake-parts' `systems` option drives `perSystem`, where the dev shells are now built.
  systemsCtl = import ./systems.nix {inherit inputs nixpkgs;};
  inherit (systemsCtl) systems pkgsFor;

  # The assembler is bound to a nixpkgs at construction time, so a host that
  # pins its own (netbook, on the 25.11 rev it boots) needs its own instance —
  # passing `nixpkgs` into the second call would be silently dropped by `...`.
  mkNixosHostWith = nixpkgs: import ../lib/mk-nixos-host.nix {inherit nixpkgs inputs self;};
  # Compiled fleet inventory (lib/inventory.nix). Parsed once here and shared
  # into module chains, checks and packages — hosts never re-parse inventory.toml.
  inventory = import ../lib/inventory.nix {inherit lib;};
  # modules.toml parsed once like the inventory: flake/policies.nix eval-first.
  modulesRegistry = ../modules.toml |> builtins.readFile |> builtins.fromTOML;
  # The names a chain uses (`moduleFiles.<name>`) come from the walk, not from
  # this file's outputs, so the chains can be named without a cycle.
  nixFilesCtl = import ../lib/nix-files.nix {inherit lib;};
  nixRegistry = import ./nix-registry.nix {inherit lib nixFilesCtl;};
  # Every comment line in the tree, classified (lib/nix-comments.nix): the census
  # behind `#nix-comments-are-pointers` and `checks:nix:comments`.
  nixCommentsCtl = import ./nix-comments.nix {
    inherit lib;
    inherit (nixFilesCtl) paths;
  };
  moduleSets = import ./module-sets.nix {
    inherit inputs self lib inventory;
    moduleFiles = nixRegistry.modules;
    # Defined just below; `let` is lazy and host-inventory takes nothing from
    # moduleSets, so this is a forward reference, not a cycle. Injected as a
    # module arg so `home-manager-shared` can read a host's own hmFeatures.
    inherit hostInventory;
  };
  hostInventory = import ./host-inventory.nix {
    inherit lib inputs inventory;
    moduleFiles = nixRegistry.modules;
  };
  # Fleet-wide gates (per-host eval checks + the all-in-one aggregate). One binding
  # because both outputs come from the same computation.
  fleetCtl = import ./fleet-checks.nix {inherit lib systems pkgsFor self inventory;};

  # Inventory -> per-kind attrset. The kind is the only thing that decides which
  # assembler a host gets, so it is the only filter the flake needs.
  project = kind: fn:
    hostInventory
    |> lib.filterAttrs (_: host: host.kind == kind)
    |> lib.mapAttrs fn;

  # Documentation + site nav generated from the SAME compiled registry the hosts
  # use (lib/docs.nix). Built for one system: it is markdown only, so the
  # output is system-independent and does not need a per-system fan-out.
  # Per-system task list, like `homeAgents` below: flake/outputs.nix#taskListFor
  docsFor = tasks:
    import ../lib/docs.nix {
      inherit lib inventory;
      notes = agentsNotesCtl.pages;
      inherit moduleSets hostInventory tasks;
      modules = modulesRegistry;
    };

  # Skills are compiled the same way the inventory is: parsed once, validated
  # once, consumed by checks/tasks/bundles. No host config is evaluated.
  skillsCtl = import ../lib/skills.nix {inherit lib;};
  # AGENTS.nix ontology + lib/agent-notes/notes.json snapshot -> validated note
  # index + rendered pages (lib/agents-notes.nix). Note instances live on xs
  # topic agent.notes; the snapshot (task ops:notes:snapshot) is what Nix reads.
  agentsNotesCtl = import ../lib/agents-notes.nix {
    inherit lib inventory;
    claimOf = epistemicsCtl.noteClaims;
    turns = turnsCtl.entries;
  };
  homeAgentsGen = import ../lib/home-agents.nix {inherit lib inventory;};
  turnsCtl = import ../lib/agent-turns.nix {inherit lib;};
  taskListJsonFor = system: let
    taskListPkgs = pkgsFor system;
  in
    taskListPkgs.runCommandLocal "task-list.json" {
      nativeBuildInputs = [taskListPkgs.yq-go taskListPkgs.jq];
    } ''
      for f in ${../Taskfile.yml} ${../taskfiles}/*.yml; do
        yq -o=json -I=0 '.tasks // {}' "$f"
      done | jq -s 'add // {} | to_entries
        | map(.key as $k | .value as $v
              | ($v.desc // "") as $d
              | ($v.summary // "") as $s
              | [[$k, $d, $s, ""]]
                + [($v.aliases // [])[] | [., $d, $s, $k]])
        | add // []' > $out
    '';
  taskListJson = taskListJsonFor (
    builtins.currentSystem or (builtins.head systems.work)
  );
  parseTaskList = json:
    json
    |> builtins.readFile
    |> builtins.fromJSON
    |> map (p: {
      name = builtins.elemAt p 0;
      value = {
        desc = builtins.elemAt p 1;
        summary = builtins.elemAt p 2;
        hasSummary = builtins.elemAt p 2 != "";
        aliasOf = builtins.elemAt p 3;
      };
    })
    |> builtins.listToAttrs;
  taskList = parseTaskList taskListJson;
  taskListFor = system: parseTaskList (taskListJsonFor system);
  checkInventory = let
    inherit ((import ./check-inventory.nix)) byName;
    rows =
      map (name: {
        inherit name;
        kind = byName.${name};
      })
      (builtins.attrNames byName);
  in {
    inherit rows;
    names = map (r: r.name) rows;
    tsv = lib.concatMapStrings (r: "${r.kind}\t${r.name}\n") rows;
  };
  knowledgeGraphFor = tasks:
    import ../lib/knowledge-graph.nix {
      inherit lib inventory tasks;
      skills = skillsCtl;
      notes = agentsNotesCtl;
      inherit (policiesCtl) policies;
      intents = intentsCtl;
      turns = lib.importJSON ../lib/agent-turns/turns.json;
    };
  knowledgeGraphCtl = knowledgeGraphFor taskList;
  # The rules the docs state, as predicates (flake/policies.nix). Compiled once
  # and asserted by `checks.policies`; docs cite an id instead of explaining it.
  policiesCtl = import ./policies.nix {
    inherit lib;
    nixComments = nixCommentsCtl;
  };
  # Which source may settle which claim, as data (flake/epistemics.nix). Pure:
  # no pkgs, no host eval, no filesystem — the whole table is 120 lines of
  # declared attributes, so `nix eval .#epistemics.review` is a leaf read.
  epistemicsCtl = import ./epistemics.nix {inherit lib;};
  ontologyCtl = import ./ontology.nix {
    inherit lib;
    epistemics = epistemicsCtl;
  };
  # The request side of a turn: intent kinds, lane capabilities, and the admit
  # verdict between them (flake/intents.nix). Pure data — the gate field names
  # taskList ids so an intent's ending check is always resolvable.
  intentsCtl = import ./intents.nix {
    inherit lib;
    epistemics = epistemicsCtl;
    taskIds = taskList |> builtins.attrNames;
  };
  philosophyCtl = import ./philosophy.nix {};
  baguaCtl = import ./bagua.nix {
    inherit lib;
    inherit (policiesCtl) policies;
    philosophy = philosophyCtl;
    epistemics = epistemicsCtl;
    ontology = ontologyCtl;
    agentsNotes = agentsNotesCtl;
  };
  # nixFilesCtl / nixRegistry are bound above the chains: `flake/nix-registry.nix`
  # is the walk's naming layer, shared with the knowledge graph.
  # The CLI table is compiled once and projected into `legacyPackages.<system>.cli` only: a flake
  # app must be a leaf and the tree is two levels deep, so an `apps.cli` projection made
  # `nix run .#cli.<family>.<tool>` fail rather than fall through. `meta.mainProgram` carries the executable.
  cliFor = system:
    import ./cli.nix {
      inherit lib inputs system;
      pkgs = pkgsFor system;
    };
in {
  legacyPackages = import ./packages.nix {
    inherit lib systems pkgsFor inventory cliFor docsFor taskListFor knowledgeGraphFor skillsCtl agentsNotesCtl knowledgeGraphCtl self;
  };

  # No apps: the CLI tree lives in `legacyPackages.<system>.cli` and `nix run`
  # falls through to it (flake/apps must be leaves; see flake/cli.nix).
  apps = lib.genAttrs systems.work (_: {});

  # `nix flake init -t .#agent-shell` — the two entry points in templates/ that
  # turn a box into a browser-shaped agent worker without making it a host
  # (`templates/agent-shell` for an interactive shell, `agent-job` for a job).
  templates = {
    agent-shell = {
      path = ../templates/agent-shell;
      description = "Browser-shaped agent shell: agent-browser from llm-agents, numtide substituter";
    };
    agent-job = {
      path = ../templates/agent-job;
      description = "One-shot browser check that writes a JSON verdict (shaped for a clanker job)";
    };
  };

  # `checks` is the CHEAP set — it must never force a host configuration (see
  # the budget rule at the top of flake/checks.nix).
  checks = import ./checks.nix {
    inherit lib systems pkgsFor self hostInventory moduleSets skillsCtl agentsNotesCtl policiesCtl epistemicsCtl ontologyCtl knowledgeGraphCtl taskList taskListJsonFor modulesRegistry;
  };

  # Resident helpers and their Kelly arithmetic: `nix eval --json .#daemons`. The
  # registry is the decision AND its proof, so a daemon cannot be enabled by
  # memory — the policy above compares the two.
  daemons = import ./daemons.nix {inherit lib;};

  # Authority, volatility and status per source, and the go/no-go per claim:
  # `nix eval --json .#epistemics.all | toon -e`. This is the answer to "is it
  # worth reading the wiki article" that a match score cannot give.
  epistemics = epistemicsCtl;

  # flake/ontology.nix
  ontology = ontologyCtl;

  # flake/intents.nix — the request side of a turn: kind vocabulary, lane
  # capabilities, the admit verdict, and the quotient class two identical
  # dispatches share. `nix eval --json .#intents.gateReport | toon -e`.
  intents = intentsCtl;

  # flake/philosophy.nix — the mathematical lenses, each with the measurement
  # that adopted or deferred it. `nix eval --json .#philosophy | toon -e`.
  philosophy = philosophyCtl;

  # flake/bagua.nix — 8-bit Bagua oracle unifying policies × epistemics ×
  # ontology × evidence; flows into `.#agentsNotes.bagua`.
  bagua = baguaCtl;

  epistemicIndex = let
    qh = import ../lib/quotient-hash.nix {inherit lib;};
    coreItems =
      (epistemicsCtl.kindIds
        |> map (k: {
          id = "kind:${k}";
          type = "claim-kind";
          inherit (epistemicsCtl.kinds.${k}) volatility evidenceFloor persist;
          read = epistemicsCtl.table.${k}.read;
          next = epistemicsCtl.table.${k}.next;
        }))
      ++ (epistemicsCtl.sourceIds
        |> map (s: {
          id = "source:${s}";
          type = "source";
          inherit (epistemicsCtl.sources.${s}) standing volatility settles;
        }))
      ++ (ontologyCtl.entityIds
        |> map (e: {
          id = "entity:${e}";
          type = "entity";
          inherit (ontologyCtl.entities.${e}) identity member claims;
        }))
      ++ (ontologyCtl.relationIds
        |> map (r: {
          id = "relation:${r}";
          type = "relation";
          inherit (ontologyCtl.relations.${r}) from to tier;
        }))
      ++ (inventory.hosts
        |> builtins.attrNames
        |> map (h: {
          id = "host:${h}";
          type = "host";
          inherit (inventory.hosts.${h}) kind status;
        }))
      ++ (skillsCtl.skills
        |> builtins.attrNames
        |> map (s: {
          id = "skill:${s}";
          type = "skill";
          inherit (skillsCtl.skills.${s}) version tags path;
        }));
    forEpoch = epoch: {
      core = qh.mkLazyIndex {
        inherit epoch;
        items = coreItems;
      };
      graph = qh.mkLazyIndex {
        inherit epoch;
        items = knowledgeGraphCtl.graph.nodes;
      };
    };
    default = forEpoch 1;
  in {
    inherit (default) core graph;
    inherit forEpoch;
    meta = {
      epoch = 1;
      digits = 4;
      remainderBits = 8;
      bucketSpace = default.core.bucketSpace;
      cassini = default.core.cassini;
      coreCount = builtins.length coreItems;
    };
  };

  # The rules as data, looked up by id — the output IS the attrset, so an id with a dash needs
  # quotes: `nix eval .#policies."<id>".holds`, and the id list is `nix eval --json .#policies
  # --apply builtins.attrNames`. The derived queries (citedIds, danglingCitations, uncitedPolicies,
  # unenforcedHardRules) stay inside `flake/checks.nix`, their only consumer — exporting them here
  # was four root outputs nothing read.
  inherit (policiesCtl) policies;

  # Per-host evaluation gate, one host per attribute so a run costs one host's evaluator heap
  # instead of the whole fleet's. Not part of `checks` because `nix flake check` forces every
  # attribute of that output in a single process. Drive it with `task checks:host:HOST=` (one) or
  # `task checks:hosts` (sequential sweep); CI runs the affected hosts.
  hostChecks = import ./host-checks.nix {
    inherit lib systems pkgsFor self hostInventory;
  };

  # Every microVM guest's runner, addressable as an attribute instead of a `./result-*` symlink in
  # the checkout: `nix build .#microvmRunners.<name>` prints the store path, and `nix eval --raw`
  # gives it without building. Membership is the inventory (`category = "microvm"`), so a new guest
  # is reachable the moment it is registered — nothing here names it.
  microvmRunners =
    inventory.hosts
    |> lib.filterAttrs (_: host: host.category == "microvm")
    |> lib.mapAttrs (name: _: self.nixosConfigurations.${name}.config.microvm.declaredRunner);

  # The fleet gate, in two shapes (see flake/fleet-checks.nix):
  #   fleetHostChecks.<system>.<host> — one host per attribute, membership from the
  #                                    compiled inventory. What the nightly gate
  #                                    starts, one systemd unit per host.
  #   fleetChecks.<system>            — all active hosts as one derivation. Tidy, but
  #                                    forces every host's config in one evaluator
  #                                    (measured 5.1 GiB / 12 hosts), so it is for CI
  #                                    and operators, not the nightly.
  inherit (fleetCtl) fleetChecks fleetHostChecks;

  # Per-host RUNTIME gate: boot the host's real module graph in a VM and fail unless stage-1
  # reaches stage-2 (`task checks:boot HOST=<host>`). Separate output for the same reason as
  # `hostChecks` — one boot test is one full host evaluation plus a QEMU run, and `nix flake check`
  # forces every attribute of `checks` in one process. See flake/boot-checks.nix for the proof shape.
  hostBootChecks = import ./boot-checks.nix {
    inherit lib inputs systems pkgsFor self hostInventory moduleSets;
  };

  # `nix fmt` = the repo's canonical formatter, so the tool is reachable through
  # the flake instead of only through the task script that wraps it. alejandra,
  # never nixpkgs-fmt: the latter would rewrite ~170 of the 187 tracked files.
  formatter = lib.genAttrs systems.work (system: (pkgsFor system).alejandra);

  # The cache addresses as data, for scripts that need one without importing
  # half a host: `nix eval --raw .#cacheRegistry.caches.harmonia.url`. Pure data
  # from lib/cache-registry.nix, so a script never carries its own copy of a URL.
  cacheRegistry = import ../lib/cache-registry.nix;

  # --- the three host assemblers --------------------------------------------
  # One per kind, because the kind decides the assembler: nixpkgs.nixosSystem,
  # nix-darwin's darwinSystem, and a standalone home-manager configuration that
  # builds its own pkgs. Per-host specialArgs from host-inventory override the
  # { inherit inputs self; } default (see lib/mk-nixos-host.nix).
  nixosConfigurations = project "nixos" (hostName: host:
    (mkNixosHostWith (host.nixpkgs or nixpkgs)) {
      inherit hostName;
      inherit (host) system;
      modules = moduleSets.hostModules host;
      specialArgs = host.specialArgs or {inherit inputs self;};
    });

  darwinConfigurations = project "darwin" (name: host:
    inputs.nix-darwin.lib.darwinSystem {
      inherit (host) system;
      modules =
        # The inventory key as hostName, same as mk-nixos-host does for NixOS:
        # nix-darwin's `networking.hostName` defaults to null, and HM modules
        # that read it (`fleetHost`, sops.nix) interpolate null into a string.
        [{networking.hostName = lib.mkDefault name;}]
        ++ moduleSets.hostModules host;
      specialArgs = host.specialArgs or {inherit inputs self;};
    });

  homeConfigurations = project "home" (name: host:
    inputs.home-manager.lib.homeManagerConfiguration {
      # `fleetHost` is the attrs key, which is the inventory name — the same key `.#homeAgents` uses,
      # so `~/AGENTS.md` resolves for every standalone host. `hostInventory` rides extraSpecialArgs
      # (not _module.args): only an externally provided arg may drive `imports` — _module.args
      # resolves through `config`, which is the imports-position recursion trap.
      extraSpecialArgs =
        (host.extraSpecialArgs or {})
        // {
          inherit inputs self hostInventory;
          fleetHost = name;
          # Leaf lists for user.base/user.ai — the same per-host data the
          # embedded and container chains resolve, so a standalone host's
          # `hmBase`/`hmAi` fields take effect here too.
          hmBaseFeatures = host.hmBase or (import self.modules."global.user").hmBaseFeatures;
          hmAiFeatures = host.hmAi or (import self.modules."global.user").hmAiFeatures;
        };
      # Standalone HM hosts build their own pkgs; none needs an overlay, so the package set is the one `legacyPackages` already is.
      pkgs = nixpkgs.legacyPackages.${host.system};
      modules = moduleSets.hostModules host;
    });

  # The generated markdown tree, the skills bundle and the two JSON documents are per-system
  # packages on both Linux architectures: they are bash plus writeText over already-compiled values,
  # so `nix build .#artifacts.docs` works wherever the repo is checked out instead of asking an
  # aarch64 host for a foreign x86_64 attribute. The rendered site is `.#sites.fleet-docs-site` (lib/aki-site.nix).

  # Fast, cached entry point: `nix eval .#inventory.hosts.<host>.role` reads the
  # compiled registry WITHOUT evaluating a single host configuration.
  inherit inventory;
  inherit modulesRegistry;

  # --- the .nix tree as flake outputs ---------------------------------------
  # `nixFiles` is the walk (every tracked file, nested by directory, path-valued)
  # and `modules` names every file under `modules/` for import
  # (`profiles.base-node`), the vocabulary the chains, hosts and modules use. Pure
  # data: naming a file evaluates no host, and
  # `nix eval .#nixFiles.modules.services.zettel-graph` is a leaf read.
  inherit (nixRegistry) nixFiles modules;

  # `.#nixFileRegistry` is the diagnostic surface for the two above: how many
  # files the walk found, how many each namespace names, and what would break a
  # name (`duplicates`, `dangling`). Read by `checks.<system>.nix-registry`.
  nixFileRegistry = nixRegistry.registry;

  # --- agent context plane --------------------------------------------------
  # `nix eval .#agentSkills.count` / `.#agentSkills.byTag.nix` are the live
  # index; `.agents/README.md` routes to it instead of keeping a second table.
  # `skillsCtl.indexJson` is that same index serialized, used only where a
  # string is needed (the bundle below); as a root output it was a second path
  # to one fact with no reader.
  agentSkills = skillsCtl.index;

  # Prose budgets as data (flake/prose-budget.nix), gated by #agent-prose-budget.
  proseBudget = import ./prose-budget.nix {inherit lib;};

  # `.#liveLegCoverage` — which hosts proved the live HM leg on themselves (flake/live-leg.nix).
  liveLegCoverage = import ./live-leg.nix {inherit inventory;};

  # The memory/recall layer map (flake/memory.nix): the table HOME-PREAMBLE.md
  # restates in prose. `nix eval .#memoryLayers` is the compile/consistency gate.
  memoryLayers = import ./memory.nix {inherit lib;};

  # Comment census, gated by #nix-comments-are-pointers; the task pointers are
  # resolved by `checks:nix:comments`.
  nixComments = nixCommentsCtl;

  inherit checkInventory;

  # `~/AGENTS.md` per host: fleet preamble + compiled host card + persona.
  # Consumed by the home activation script as a store symlink.
  #
  # `builtins.toFile`, not a derivation: this artifact is pure text, and a
  # derivation pinned to x86_64 cannot be built at all on an aarch64 host —
  # installing delphi failed on `AGENTS-delphi.md.drv` with "required system
  # x86_64-linux" (2026-10-20). toFile has no builder, so the same text is
  # available on every architecture.
  homeAgents = lib.genAttrs (builtins.attrNames hostInventory) (
    h: builtins.toFile "AGENTS-${h}.md" (homeAgentsGen.mkText h)
  );

  # AGENTS.nix as a query surface: `nix eval .#agentsNotes.index` (no host
  # eval). The document itself is typed data (`api`); JSON is made at the edge
  # by `.#artifacts.agents-notes`, not carried here as a string.
  agentsNotes = {
    inherit (agentsNotesCtl) api schemaVersion counts issues ok snapshot ontology index notes byHost byModule byTask byDoc byStatus lineage origins frontier open;
    agentTurns = turnsCtl.api;
    bagua = baguaCtl.toAgentsNotes;
  };

  # Structural projection: hosts × skills × docs × mentions. `jq`-queryable
  # today, Cypher-exportable if an external graph database ever exists. The
  # store artifact a non-evaluating consumer reads is `.#artifacts.knowledge-graph`.
  knowledgeGraph = {
    inherit (knowledgeGraphCtl) graph cypher;
    evidence = let
      edges = knowledgeGraphCtl.graph.edges;
      count = p: lib.count p edges;
    in {
      total = builtins.length edges;
      recorded = count (e: e ? evidence);
      claimKinds = epistemicsCtl.kindIds;
      recordedEdges =
        map (e: {
          inherit (e) from to type evidence;
          because = e.because or "";
        })
        (builtins.filter (e: e ? evidence) edges);
      relations =
        lib.mapAttrs (r: rel: {
          defaultTier = rel.tier;
          producedBy = epistemicsCtl.evidence.${rel.tier}.producedBy;
          edges = count (e: e.type == r);
          recorded = count (e: e.type == r && e ? evidence);
          canCarry = epistemicsCtl.canCarry rel.tier;
        })
        ontologyCtl.relations;
      inherit (knowledgeGraphCtl) unresolvedCitations;
    };
  };
}

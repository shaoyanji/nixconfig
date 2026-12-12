# `legacyPackages.<system>` as a tree, not a bag: one namespace per kind of artifact —
# sites, artifacts, servers, cli. The CLI tree is imported from flake/cli.nix, so
# a tool cannot exist in one namespace and be missing from the other.
{
  lib,
  systems,
  pkgsFor,
  cliFor,
  inventory,
  docsFor,
  taskListFor,
  knowledgeGraphFor,
  skillsCtl,
  agentsNotesCtl,
  knowledgeGraphCtl,
  self,
}: let
  feedHost = name: h: let
    bullets = label: values:
      values
      |> lib.concatStringsSep ", "
      |> (joined: "\n- ${label}: ${joined}")
      |> lib.optionalString (values != []);
    # Prose fields are whole sentences, not labels. Comma-joining them produced
    # "...plus the sops/nix-index HM modules., Steam runs under ..." — a broken
    # sentence where the reader cannot tell where one note ends. One sub-bullet per
    # entry instead. Short label fields (traits, key services) stay `bullets`.
    prose = label: values:
      values
      |> lib.concatMapStringsSep "\n" (v: "  - ${v}")
      |> (joined: "\n- ${label}:\n" + joined)
      |> lib.optionalString (values != []);
    lines =
      [
        "## ${name}"
        "- role: ${h.role}"
        "- status: ${h.status}${lib.optionalString (h.status_detail != "") " — ${h.status_detail}"}"
        "- kind/arch: ${h.kind} / ${h.arch}"
        "- flake: ${lib.boolToString (h.kind != "external" && h.flake)} (managed: ${lib.boolToString h.managed}, ci: ${lib.boolToString h.ci})"
      ]
      ++ lib.optional (h.hardware.model != "") "- hardware: ${h.hardware.cpu} / ${h.hardware.ram}"
      ++ lib.optional (h.hardware.storage_layout != "") "- storage: ${h.hardware.storage_layout}"
      ++ lib.optional (h.network.lan_ip != "") "- lan: ${h.network.lan_ip}"
      ++ lib.optional (h.network.tailscale_ip != "") "- tailnet: ${h.network.tailscale_ip}"
      ++ lib.optional (h.persona.title != "") "- persona: ${h.persona.title} (tier: ${h.persona.compute_tier})"
      ++ lib.optional (h.persona.system_prompt_hint != "") "- hint: ${h.persona.system_prompt_hint}"
      ++ lib.optional (h.software.module_chain != "") "- module chain: ${h.software.module_chain}";
    lists =
      bullets "traits" h.software.traits
      + bullets "key services" h.software.key_services
      + bullets "allowed tasks" h.persona.allowed_tasks
      + bullets "constraints" h.persona.constraints
      + prose "notes" h.notes;
  in
    lib.concatStringsSep "\n" lines + lists + "\n";
in
  lib.genAttrs systems.work (system: let
    pkgs = pkgsFor system;
    cli = cliFor system;
    # Imported once: `lib/cv-ats-site.nix` audits the CVs this build ships.
    mattSite = import ../lib/matt-site.nix {inherit pkgs lib;};
    # The one serializer. `pkgs.formats.json` validates the value against the
    # JSON type at eval time, so an attribute that cannot be represented fails
    # here instead of producing a broken artifact nobody parses until runtime.
    json = pkgs.formats.json {};
  in {
    sites =
      {
        # Aki explorer site: fed the COMPILED registry, so its host matrix cannot
        # disagree with the hosts or with the markdown docs built from the same value.
        fleet-docs-site = import ../lib/aki-site.nix {
          inherit pkgs lib inventory;
          knowledgeGraph = knowledgeGraphFor (taskListFor pkgs.system);
        };

        # bountystash.com is the console in `shaoyanji/bountystash-console`, not a
        # Nix output: it is deployed from its own build, and its data
        # (lib/bountystash/portfolio.json) now feeds only the Gemini capsule.

        # matt.bountystash.com — the personal page: data in lib/matt/profile.json,
        # one CSS file, no JavaScript.
        matt-site = mattSite;

        # lumi.bountystash.com — HTML experiments in Ryoku style, one derivation
        # per page joined only at publication so the index can grow incrementally.
        lumi-html-experiments = import ../lib/lumi-html/site.nix {inherit pkgs lib;};
        lumi-gemini-capsule = import ../lib/lumi-html/gemini.nix {inherit pkgs lib;};
        vera-gemini-capsule = import ../lib/vera-gemini.nix {inherit pkgs lib inventory;};

        # The audit as its own surface (`lib/cv-ats-site.nix`), so publishing it
        # cannot rewrite the page a cold-mail recipient opens (`lib/cv-ats-site.nix`).
        cv-ats-site = import ../lib/cv-ats-site.nix {
          inherit pkgs lib;
          inherit mattSite;
        };

        # bountystash.com as a bug-bounty and vulnerability programme. A concept
        # mockup with sample data and its own Pages project, so it can never be
        # confused with the console or overwrite it on deploy.
        bountystash-mockup = import ../lib/bountystash-mockup.nix {inherit pkgs lib;};
      }
      // lib.optionalAttrs (system == "aarch64-linux") {
        # delphi's two surfaces: the public dossier and the tailnet console, from one
        # evaluated structure (`lib/delphi-site.nix`).
        #
        # This IS the artifact nginx serves — `system.build.delphiSite` from the host's
        # own evaluation, including `services.servicePortal.cards` — because a second,
        # card-less build under the same name was a preview that showed an empty console
        # while the live page listed four mounts. It costs a host evaluation to read, so
        # it lives outside the per-system set below only for delphi's architecture: a
        # package set for another system would hold a foreign derivation that a local
        # `nix build` can only satisfy by spending a builder's budget.
        delphi-site = self.nixosConfigurations.delphi.config.system.build.delphiSite;
      };

    artifacts = {
      # Machine-readable registry, pretty-printed for diffing. Consume this instead
      # of re-parsing inventory.toml with `yq` in scripts: it is already validated,
      # defaults-normalised and carries the derived counts.
      inventory-json = pkgs.runCommand "inventory.json" {nativeBuildInputs = [pkgs.jq];} ''
        jq . ${json.generate "inventory.compiled.json" inventory.compiled} > $out
      '';

      # The agent feed: every Nix host's role, persona hint, hardware, traits and
      # operational notes as one compiled document. This is where the commentary
      # that used to live as Nix comments is meant to land.
      fleet-feed = pkgs.writeText "FLEET-FEED.md" (
        let
          m = inventory.metadata;
          d = inventory.derived;
          hostCards =
            inventory.nixHosts
            |> lib.mapAttrsToList feedHost
            |> lib.concatStringsSep "\n";
          externalRows =
            inventory.externalHosts
            |> lib.mapAttrsToList (name: h: "- ${name}: ${h.role} (${h.status})")
            |> lib.concatStringsSep "\n";
        in
          ''
            # ${m.title}

            ${m.description}

            Compiled from `inventory.toml` (schema v${m.version}) by `lib/inventory.nix`.

            - devices: ${toString d.total} (nix: ${toString d.nix}, external: ${toString d.external})
            - active: ${toString d.active} (nix: ${toString d.activeNix}, external: ${toString d.activeExternal})
            - wip: ${toString d.wip}, preserved: ${toString d.preserved}

          ''
          + hostCards
          + ''
            ## Non-Nix devices

            ${externalRows}
          ''
      );

      # Text only: install pages, copy a tree, serialize JSON. Every one of these
      # is bash plus writeText, so it builds in well under a second on either
      # architecture. They were once gated to x86_64-linux, which made
      # `nix build .#artifacts.docs` on an aarch64 host resolve the foreign
      # `legacyPackages.x86_64-linux` attribute and fail for want of an x86 builder:
      # the gate created the failure it was written to prevent.
      # Per-system task list: flake/outputs.nix#taskListFor
      docs = (docsFor (taskListFor pkgs.system)).mkDocs pkgs;

      # Every skill tree plus the compiled index, for consumers that want one
      # path instead of a directory walk.
      agent-skills-bundle = pkgs.runCommand "agent-skills-bundle" {} ''
        mkdir -p $out
        cp -a ${../.agents/skills} $out/skills
        cp ${json.generate "agent-skills-index.json" skillsCtl.index} $out/index.json
        chmod -R u+w $out
      '';

      # The two agent-context documents, serialized from the typed values the
      # roots (`.#agentsNotes.api`, `.#knowledgeGraph.graph`) already expose.
      agents-notes = json.generate "agents-notes.json" agentsNotesCtl.api;
      knowledge-graph = json.generate "knowledge-graph.json" knowledgeGraphCtl.graph;

      # An application packet from the committed fictional corpus — the same
      # builder `task apps:gate:packet -- <id>` drives with a live row, reachable
      # from the flake so the packet path and its page assertions are not only a
      # shell script nobody runs. A packet is a document, not a site; it compiles
      # typst, so it stays out of `checks` (a check spends no build budget).
      appflow-packet-example = (import ../modules/plugins/appflow/packet.nix {inherit pkgs;}).mkPacket {
        application = ../modules/plugins/appflow/templates/example/application.json;
        resume = ../modules/plugins/appflow/templates/example/resume.json;
        letter = ../modules/plugins/appflow/templates/example/letter.json;
        name = "example";
      };
    };

    servers = {
      inherit (pkgs) simplex-chat smp-server;
      # The umbrella serves this namespace too: the same tools/os derivation
      # .#cli.serve.static-serve builds, argv[0] name included.
      static-serve = cli.packages.serve.static-serve;
    };

    cli = cli.packages;
  })

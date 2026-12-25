# Authority over a claim, as data: `settles` per source, a route per transport, a
# measured `spend` per claim kind. Rationale: AGENTS.nix `epistemics-declared`;
# reader `task ops:claim:check`, gate `checks.<system>.epistemics`.
{
  lib,
  # Kelly formula owner: flake/daemons.nix — same expression, tokens here vs seconds there.
  daemons ? import ./daemons.nix {inherit lib;},
  qh ? import ../lib/quotient-hash.nix {inherit lib;},
}: let
  # `vintage` is load-bearing on frozen sources only (a live source's is "now"); the gate in checks.<system>.epistemics refuses a frozen source without one.
  sources = {
    "fleet-compiled" = {
      what = "the compiled fleet — .#inventory, the knowledge graph, the module chains as the compiler evaluates them, never a prose copy";
      standing = "authored";
      volatility = "live";
      settles = ["fleet-fact"];
      routes = {
        eval = {
          how = "nix eval --json .#inventory.hosts | jq, or task ops:kg:<noun> for what-touches-what — ask the compiler; grep finds the prose copies this source exists to outrank";
          cost = 100;
          offline = true;
          metered = "none";
          fanout = true;
        };
      };
    };
    "repo-docs" = {
      what = "this tree — docs/, skills, AGENTS.nix, modules/*.nix";
      standing = "authored";
      volatility = "live";
      settles = ["procedure" "decision" "software-behaviour"];
      routes = {
        local = {
          how = "grep/qmd this tree";
          cost = 40;
          offline = true;
          metered = "none";
          fanout = true;
        };
      };
    };
    "vault-claims" = {
      what = "the zettelkasten's `## Claim` sections, carrying their own status";
      standing = "authored";
      volatility = "live";
      settles = ["personal-method" "decision" "project-fact"];
      routes = {
        local = {
          how = "the `## Claim` sections of ~/vaults/personal";
          cost = 80;
          offline = true;
          metered = "none";
          fanout = true;
        };
      };
    };
    "zim-shelf" = {
      what = "Kiwix ZIM archives on frieren (Wikipedia nopic, ArchWiki, Alpine)";
      standing = "snapshot";
      volatility = "frozen";
      vintage = "2026-06";
      settles = ["software-behaviour" "config-syntax" "definition" "historical-fact"];
      routes = {
        frieren = {
          how = "task ops:wiki:ask Q=... (one archive, one passage)";
          cost = 250;
          # No internet egress: the shelf is a store path. That is why it is the
          # first thing to try when a metered surface would otherwise be asked.
          offline = true;
          metered = "none";
          fanout = true;
        };
      };
    };
    "email-archive" = {
      # Correspondence, not history at large — docs/email-archive.md
      what = "the archived mailbox on delphi — every imported message with its plain-text body: what a sender communicated, on what date, to what address";
      standing = "authored";
      volatility = "live";
      settles = ["historical-fact"];
      routes.archive-api = {
        how = "curl -s \"$EMAIL_ARCHIVE_API/api/emails-search?q=…\" for the row, then /api/message-body?messageId=… for the one body — never a list dump";
        cost = 60;
        offline = false;
        metered = "none";
        fanout = true;
      };
    };
    "upstream-repo" = {
      what = "a third-party repository's own files at a pinned rev, read through the GitHub API rather than a rendered page";
      standing = "authored";
      volatility = "live";
      settles = ["upstream-declaration" "software-behaviour" "config-syntax" "current-release"];
      routes = {
        # REPO-WIDE on purpose: "Ryoku ships no cache" was answered from its
        # flake.nix alone, but the substituter lived in a module — one file
        # answering "no" is not evidence. A repo search cannot miss a module.
        "repo-search" = {
          how = "gh api -X GET search/code -f q='<term> repo:<owner>/<repo>' — then read the file at the rev that matched";
          cost = 80;
          offline = false;
          metered = "upstream";
          fanout = true;
        };
      };
    };
    "jev-decide" = {
      what = "a decision model's label for one request (TypeSafe Jev), with its probability and margin";
      standing = "unvetted";
      volatility = "live";
      vintage = "2026-11-17";
      settles = ["model-label"];
      routes = {
        classify = {
          how = "jev-decide classify --provider typesafe --text <request> --criteria <labels>";
          cost = 400;
          offline = false;
          metered = "quota";
          fanout = false;
        };
      };
    };
    "web" = {
      what = "the live internet — unversioned, unattributed, and somebody's quota";
      standing = "unvetted";
      volatility = "live";
      settles = ["current-release" "historical-fact" "definition" "software-behaviour" "config-syntax"];
      routes = {
        # Self-hosted SearXNG on the tailnet: ours to fan out, but the engines
        # behind it throttle delphi's address, so the label is `upstream`, not
        # `none` — there is no free search, only one nobody bills us for.
        "searx-tailnet" = {
          how = "curl -s 'https://delphi.cloudforest-kardashev.ts.net:8447/search?q=<urlencoded>&format=json'";
          cost = 120;
          offline = false;
          metered = "upstream";
          fanout = true;
          # Live since 2026-11-04: delphi switched with `search.formats =
          # ["html" "json"]`, and `format=json` answers 200 with results from
          # this fleet (measured from frieren; it answered 403 html-only before).
          # A route that cannot answer is declared with `needs`, not assumed to
          # work — this one no longer needs anything.
        };
        # Fallback for delphi-down or no tailnet. HTML ONLY (measured 2026-11-05:
        # format=json 403, page 200, a.url_header/h3 carry URL and title) — the
        # caller pays for a parse and the cost says so.
        "searx-envs" = {
          how = "curl -s 'https://searx.envs.net/search?q=<urlencoded>' and read the result links (a.url_header, h3) — this instance serves no format=json";
          cost = 220;
          offline = false;
          metered = "upstream";
          # Sequential only: a community instance, and a fallback asking it in
          # parallel is a fallback that gets the fleet throttled.
          fanout = false;
        };
        "web-search" = {
          how = "web_search, then read the page";
          cost = 800;
          offline = false;
          metered = "quota";
          fanout = false;
        };
      };
    };
    # `recorded`: machine-written, accountable to its schema — not an interpretation.
    "xs-turns" = {
      what = "the xs turn log on delphi — what an agent did, with its outcome and commits";
      standing = "recorded";
      volatility = "live";
      settles = ["historical-fact"];
      routes = {
        list = {
          how = "task agents:xs:list SUBJECT=... — subject-scoped, never a full dump";
          cost = 80;
          offline = false;
          metered = "none";
          fanout = true;
        };
      };
    };
    "sentinel-ledger" = {
      what = "the fleet-sentinel ledger — job runs, generation age, disk and PSI, machine-written every 15 minutes";
      standing = "recorded";
      volatility = "live";
      settles = ["fleet-state" "historical-fact"];
      routes = {
        local = {
          how = "task ops:health for the gate, task ops:ledger:toon for the events — never the raw jsonl";
          cost = 50;
          offline = true;
          metered = "none";
          fanout = true;
        };
      };
    };
  };
  sourceIds = ["fleet-compiled" "repo-docs" "vault-claims" "email-archive" "zim-shelf" "upstream-repo" "web" "jev-decide" "xs-turns" "sentinel-ledger"];

  # --- precedence ------------------------------------------------------------
  # Epistemics outranks policy: a fact can invalidate a judgment, never the
  # reverse. An override cannot silence a gate — the failure is still reported,
  # with the fact attached. Rationale: AGENTS.nix `epistemics-declared`.
  overrides = {};

  # --- the claim shapes ------------------------------------------------------
  # `volatility` is the claim's own: does the answer move? `persist` is where the
  # distilled answer is FILED — a finding with nowhere to go is researched again.
  kinds = {
    "software-behaviour" = {
      volatility = "stable";
      evidenceFloor = "resolved";
      what = "how a program behaves, its flags and formats";
      persist = "a vault claim citing the passage, or a skill line if it changes what an agent does";
    };
    "config-syntax" = {
      volatility = "stable";
      evidenceFloor = "resolved";
      what = "the shape of a config file or directive";
      persist = "a vault claim citing the passage — the syntax is the claim";
    };
    "definition" = {
      volatility = "stable";
      evidenceFloor = "asserted";
      what = "what a term means";
      persist = "a vault claim, so the next question is a lookup";
    };
    "historical-fact" = {
      volatility = "stable";
      evidenceFloor = "resolved";
      what = "what happened, and when";
      persist = "a vault claim with the date and the source — a message becomes a zettel whose `source:` names `message:<id>`";
    };
    "current-release" = {
      volatility = "moving";
      evidenceFloor = "resolved";
      what = "the version, default or state of something today";
      persist = "nothing durable — record the date and version in the answer, not the corpus";
    };
    "personal-method" = {
      volatility = "stable";
      evidenceFloor = "asserted";
      what = "how I work, and why";
      persist = "the doc that governs how we work, or a new `## Claim` in the vault with its status";
    };
    "decision" = {
      volatility = "stable";
      evidenceFloor = "asserted";
      what = "what this fleet chose to do";
      persist = "a note on the xs notes bus (kind=decision) plus the doc the decision governs";
    };
    "project-fact" = {
      volatility = "stable";
      evidenceFloor = "asserted";
      what = "a fact about my own projects";
      persist = "a `## Claim` in the vault";
    };
    "procedure" = {
      volatility = "stable";
      evidenceFloor = "asserted";
      what = "the steps to accomplish something here";
      persist = "docs/, a skill body, or a playbook row — a procedure an agent cannot follow is a paragraph";
    };
    "fleet-fact" = {
      volatility = "stable";
      evidenceFloor = "resolved";
      what = "a compiled fact about these hosts";
      persist = "the compiled source (inventory.toml or the module), never a prose copy";
    };
    "fleet-state" = {
      volatility = "moving";
      evidenceFloor = "resolved";
      what = "the live state of a host, job or service — true now, stale within the hour";
      persist = "nothing durable — the ledger is the record; only a recurring failure earns a note on the xs notes bus";
    };
    "model-label" = {
      volatility = "moving";
      evidenceFloor = "extracted";
      what = "which playbook a request belongs to, as a probability";
      persist = "the turn log, with the label and its margin — never a fact";
    };
    "upstream-declaration" = {
      volatility = "moving";
      evidenceFloor = "resolved";
      what = "what a third-party project declares or omits — a substituter, a default, a pin — and what our host therefore inherits by using it. An ABSENCE is the claim that needs the most care: one file answering 'no' is not evidence, because the declaration is usually in a module the flake does not mention";
      persist = "a note on the xs notes bus only when it changes what this fleet does; cite the rev, because the project's own file is the record and it moves";
    };
  };
  kindIds = ["software-behaviour" "config-syntax" "definition" "historical-fact" "current-release" "personal-method" "decision" "project-fact" "procedure" "fleet-fact" "fleet-state" "upstream-declaration" "model-label"];

  rankOf = tier:
    if builtins.hasAttr tier evidence
    then evidence.${tier}.rank
    else 99;

  # A lattice, not a rank: existence and intent are independent axes, neither
  # implies the other. `rank` is display order only; `carries` reads axis
  # coverage off .#epistemics.evidence — floor "extracted" demands nothing.
  floorAxes = floor:
    if floor == "verified"
    then ["existence" "intent"]
    else if floor == "asserted"
    then ["intent"]
    else if floor == "resolved"
    then ["existence"]
    else [];

  carries = kind: tier:
    builtins.hasAttr kind kinds
    && builtins.hasAttr tier evidence
    && builtins.all (a: builtins.elem a evidence.${tier}.axes) (floorAxes kinds.${kind}.evidenceFloor);

  canCarry = tier: kindIds |> builtins.filter (k: carries k tier);

  standingTier = {
    authored = 0;
    recorded = 1;
    snapshot = 2;
    unvetted = 3;
  };
  # Whose quota a consultation spends. This is the resource axis: `none` costs
  # nothing but our own CPU, and everything else has a ceiling somebody enforces.
  meteredTier = {
    none = 0;
    upstream = 1;
    quota = 2;
    paid = 3;
  };

  evidence = {
    verified = {
      rank = 0;
      axes = ["existence" "intent"];
      producedBy = "person";
      what = "a person declared it AND the declaration is wired into the compiled source — the artifact exists and the sentence names it; the declaring act is the person's, the compiler only confirms";
      cannot = "that the world outside this fleet agrees: verification is internal — the gate proves the wiring, never the wisdom of what was wired";
      promote = "nothing higher in this lattice — a verified claim is maintained, not promoted, and it decays the day the wiring it names is removed";
    };
    asserted = {
      rank = 1;
      axes = ["intent"];
      producedBy = "person";
      what = "a person wrote it down; it holds because it was declared, not because a tool confirmed it";
      cannot = "existence or agreement: an assertion is accountable, not verified — it cannot carry a claim whose floor demands the artifact be looked up";
      promote = "the artifact it names exists and is referenced from the compiled source — a task, a module, a gate — and it becomes verified";
    };
    resolved = {
      rank = 2;
      axes = ["existence"];
      producedBy = "compiler";
      what = "the far end was looked up in a registry and exists; the link is proven, the meaning is not";
      cannot = "intent or agreement: a resolved id proves the target exists, never that a person stands behind the sentence about it";
      promote = "a person adopts the resolved target in a declaration — and it becomes verified, existence and intent both";
    };
    extracted = {
      rank = 3;
      axes = [];
      producedBy = "machine";
      what = "a token or an import path matched the text; a candidate for a relation, never a proof";
      cannot = "a relation: the same word can name two things, and an import can sit on a branch no host enables";
      promote = "resolve the match — parse the frontmatter, look the id up in its registry, or read the file — and it becomes the resolved tier";
    };
  };
  evidenceIds = ["verified" "asserted" "resolved" "extracted"];

  # --- the epistemic posture (flake/checks.nix gate) ------------------------
  # Turn rhythm as data; `AGENTS.md` prose copy, checked against flake/checks.nix
  # so neither can drift; reader `.#epistemics.posture`.
  posture = {
    name = "bagua_protocol";
    version = "2.1";
    strict = false;
    outputLanguage = "en";
    maxGlyphs = 3;
    noConsecutiveDuplicates = true;
    subtitleRule = "dynamic act in this turn; never repeat static role names";
    format = "{glyph} [{act}] — {delta}";
    scope = {
      glyphs = ["replies" "handoffs" "xs.rationale" "note.summary" "note.body" "commit.body"];
      plainAscii = ["subject" "outcome" "claims" "action_prefix" "enums" "commit.subject"];
    };
    postures = {
      yang = {
        mode = "operational";
        when = "executing verified queues — the next step is grounded and the work is a delta";
      };
      yin = {
        mode = "exploratory";
        when = "specs, failures or drift are ambiguous — the ground is what is being sought";
      };
    };
    order = ["synthesize" "validate" "ground" "act" "tension" "uncertainty" "halt" "eof"];
    fanInOrder = ["halt" "tension" "uncertainty" "validate" "act" "ground" "synthesize" "eof"];
    staleRef = {
      posture = "uncertainty";
      forces = "validate";
    };
    trigrams = {
      synthesize = {
        glyph = "☰";
        name = "qian";
        bits = "111";
        act = "synthesize";
        means = "commit cleanly; zero hedging";
        requires = ["ground_or_validate" "no_active_uncertainty"];
        blockedBy = ["uncertainty" "tension"];
      };
      validate = {
        glyph = "☱";
        name = "dui";
        bits = "110";
        act = "validate";
        means = "name external tool, check, or source";
        requires = ["target_ref"];
      };
      ground = {
        glyph = "☲";
        name = "li";
        bits = "101";
        act = "ground";
        means = "cite exact output/diff/sha or mark missing";
        requires = ["provenance"];
      };
      act = {
        glyph = "☳";
        name = "zhen";
        bits = "100";
        act = "act";
        means = "mutate/dispatch one bounded step";
        requires = ["ground_or_dry_run"];
        blockedBy = ["uncertainty"];
      };
      tension = {
        glyph = "☴";
        name = "xun";
        bits = "011";
        act = "tension";
        means = "name exact blocker/conflict; hold";
        requires = ["typed_blocker"];
        blocks = ["synthesize"];
      };
      uncertainty = {
        glyph = "☵";
        name = "kan";
        bits = "010";
        act = "uncertainty";
        means = "name unknown/drift; block ☰ and ☳";
        requires = ["explicit_gap"];
        interrupts = ["ground"];
        blocks = ["synthesize" "act"];
        resolvedBy = ["ground" "halt"];
      };
      halt = {
        glyph = "☶";
        name = "gen";
        bits = "001";
        act = "halt";
        means = "stop loop; re-anchor to user intent";
        requires = ["stop_reason"];
      };
      eof = {
        glyph = "☷";
        name = "kun";
        bits = "000";
        act = "eof";
        means = "out-of-band transport/end only";
        requires = ["out_of_band_only"];
        transportOnly = true;
      };
    };
  };

  # Content SHAPE, not force: a proposal is decision-shaped at proposal
  # strength; whether the fleet decided lives in the note's `status`.
  noteClaims = {
    decision = "decision";
    proposal = "decision";
    open = "project-fact";
    experiment = "project-fact";
    handoff = "procedure";
    reference = "definition";
  };

  storeRoutes = {
    "software-behaviour" = "frieren postgres projection (note+turn repo-path join) plus repo-docs and skills";
    "config-syntax" = "repo-docs and skills, checked against the compiled module surface";
    definition = "xs agent.notes reference notes (snapshot lib/agent-notes/notes.json)";
    "historical-fact" = "delphi email-archive plus xs agent.turns for who did what and when";
    "current-release" = "upstream-repo (GitHub API at the pinned rev)";
    "personal-method" = "vault-claims (~/vaults/personal) via vault inbox and zettel-graph";
    decision = "xs agent.notes (snapshot lib/agent-notes/notes.json): why and exit";
    "project-fact" = "xs agent.turns for live state; xs agent.notes for intent; postgres joins both";
    procedure = "xs agent.notes handoff notes plus docs/ and skills";
    "fleet-fact" = "compiled fleet surfaces (.#inventory, .#knowledgeGraph)";
    "fleet-state" = "frieren postgres projection (turn/note) and task ops:health";
    "model-label" = "jev-decide (TypeSafe Jev) with probability and margin";
    "upstream-declaration" = "upstream-repo (GitHub API at the pinned rev)";
  };

  # --- measured settling rates ----------------------------------------------
  # Only where somebody ran the measurement: ev = tokens saved minus tokens spent
  # on a miss. A negative ev is a source that looks authoritative and is not worth it.
  spend = {
    "zim-shelf" = {
      "personal-method" = {
        p = 0.007;
        save = 800.0;
        measured = "2026-11-04 · every `## Claim` in the vault run verbatim (141): 1 supported";
      };
      "software-behaviour" = {
        # A ceiling cannot establish the positive expectation Kelly requires;
        # `judge` refuses on the `bias` field below.
        p = 0.5;
        save = 800.0;
        bias = "high";
        measured = "2026-11-04 · 8 concrete software queries, hand-picked (biased high): 4 supported — lifting the refusal takes an unbiased sample (queries drawn blind, e.g. from the xs turn log) with `bias` removed";
      };
    };
  };

  # --- routes ----------------------------------------------------------------
  # Unmetered before metered, then price. `or 99` rather than a crash: an
  # unlabelled `metered` is named by checks.<system>.epistemics, which a sort-time error would hide.
  preferredRoute = src: let
    ranked =
      (src.routes |> lib.mapAttrsToList (n: v: v // {name = n;}))
      |> lib.sort (a: b: let
        ka = (meteredTier.${a.metered} or 99) * 10000 + a.cost;
        kb = (meteredTier.${b.metered} or 99) * 10000 + b.cost;
      in
        ka < kb);
  in
    ranked |> builtins.head;

  spendFor = name: kind:
    (spend.${name} or {}).${kind} or null;

  # --- the five refusals -----------------------------------------------------
  # Order matters: a measurement outranks a declaration — the measured refusal
  # is the more informative answer regardless of what `settles` says. Unmeasured
  # pairs permit by default (else every read grounds), so missing ≠ valuable.
  judge = kind: name: let
    src = sources.${name};
    k = kinds.${kind};
    route = preferredRoute src;
    s = spendFor name kind;
    ev =
      if s == null
      then null
      else daemons.ev s.p s.save route.cost;
    # bias=high makes ev a ceiling: negative ceiling is a certain refusal (the
    # Kelly branch), positive ceiling establishes nothing — no licensed spend.
    biased = s != null && (s.bias or null) != null;
    base = {
      inherit name;
      inherit (route) cost offline metered fanout how;
      inherit ev;
    };
  in
    if k.volatility == "moving" && src.volatility == "frozen"
    then
      base
      // {
        go = false;
        # Its silence and its agreement are equally uninformative here.
        why = "frozen at ${src.vintage}; a snapshot cannot settle a moving fact";
      }
    else if ev != null && ev <= 0.0
    then
      base
      // {
        go = false;
        why = "kelly ${lib.strings.floatToString ev}: measured p ${lib.strings.floatToString s.p} does not pay for ${toString route.cost} tokens";
      }
    else if !(builtins.elem kind src.settles)
    then
      base
      // {
        go = false;
        why = "no authority over ${kind}";
      }
    else if biased
    then
      base
      // {
        go = false;
        why = "p ${lib.strings.floatToString s.p} is a biased-${s.bias} bound, not a rate — kelly needs an unbiased measurement before this spend is licensed";
      }
    else
      base
      // {
        go = true;
        # Standing first (who is accountable), then whose quota, then price.
        key = standingTier.${src.standing} * 1000000 + meteredTier.${route.metered} * 10000 + route.cost;
        why = "${src.standing}, ${src.volatility}, ${route.metered}";
      };

  forKind = kind: let
    verdicts = sourceIds |> map (judge kind);
    permitted =
      verdicts
      |> builtins.filter (v: v.go)
      |> lib.sortOn (x: x.key);
    strip = v: {
      inherit (v) name cost why offline metered fanout ev how;
    };
    first =
      if permitted == []
      then null
      else (permitted |> builtins.head);
  in {
    inherit kind;
    read =
      if first == null
      then null
      else first.name;
    next =
      if first == null
      then "nothing declared can settle this: ask a person, or measure it"
      else first.how;
    store = storeRoutes.${kind};
    # Where the answer goes once it is known — the step that makes the next
    # lookup an offline one.
    inherit (kinds.${kind}) persist;
    floor = kinds.${kind}.evidenceFloor;
    # The lattice in the data, so no consumer re-derives (or ranks) it.
    floorAxes = floorAxes kinds.${kind}.evidenceFloor;
    evidenceRank = rankOf kinds.${kind}.evidenceFloor;
    order = permitted |> map strip;
    never =
      verdicts
      |> builtins.filter (v: !v.go)
      |> map strip;
  };

  standingPrior = {
    authored = 0.85;
    recorded = 0.80;
    snapshot = 0.60;
    unvetted = 0.25;
  };

  snrFor = kind: name: let
    s = spendFor name kind;
    rawP =
      if s != null
      then s.p
      else standingPrior.${sources.${name}.standing} or 0.25;
    p =
      if rawP < 0.001
      then 0.001
      else if rawP > 0.999
      then 0.999
      else rawP;
  in
    p / (1.0 - p);

  routeBandwidth = route:
    if !(route.fanout or false)
    then 0.0
    else if builtins.elem (route.metered or "") ["quota" "paid"]
    then 0.0
    else if (route.offline or false) && (route.metered or "") == "none"
    then 4.0
    else if (route.metered or "") == "none"
    then 2.0
    else 1.0;

  shannonHartley = qh.shannonCapacity;

  routeSpeedRank = kind: let
    row = forKind kind;
    items =
      map (v: {
        id = v.name;
        bandwidth = routeBandwidth v;
        snr = snrFor kind v.name;
        latencyMs = v.cost * 1.0;
      })
      row.order;
  in
    qh.paretoParityRank {inherit items;};

  heartbeatFor = {
    kind,
    budget ? 400,
    epoch ? 1,
  }: let
    row = forKind kind;
    q = qh.epochQuotient {
      inherit epoch;
      key = kind;
      digits = 4;
      remainderBits = 8;
    };
    eligible =
      row.order
      |> builtins.filter (v:
        v.fanout
        && !(builtins.elem v.metered ["quota" "paid"])
        && v.cost <= budget);
    allocated =
      builtins.foldl' (
        acc: v: let
          s = spendFor v.name kind;
          p =
            if s != null
            then s.p
            else standingPrior.${sources.${v.name}.standing} or 0.25;
          save =
            if s != null
            then s.save
            else budget * 1.0;
          kf = daemons.kellyFraction p save (v.cost * 1.0);
          snr = snrFor kind v.name;
          bandwidth = routeBandwidth v;
          capacityBits = shannonHartley {inherit bandwidth snr;};
          maxByBudget = builtins.div acc.rem v.cost;
          scaled = builtins.floor (capacityBits * kf + 0.9999);
          fanoutWidth =
            if kf <= 0.0 || capacityBits <= 0.0 || maxByBudget < 1
            then 0
            else if scaled < 1
            then 1
            else if scaled > maxByBudget
            then maxByBudget
            else scaled;
          routeCost = fanoutWidth * v.cost;
        in
          if fanoutWidth <= 0
          then acc
          else {
            rem = acc.rem - routeCost;
            routes =
              acc.routes
              ++ [
                {
                  inherit (v) name cost offline metered fanout how;
                  kellyFraction = kf;
                  inherit snr bandwidth capacityBits fanoutWidth routeCost;
                }
              ];
          }
      ) {
        rem = budget;
        routes = [];
      }
      eligible;
    planned = allocated.routes;
    totalCapacityBits = builtins.foldl' (acc: r: acc + r.capacityBits) 0.0 planned;
    totalFanout = builtins.foldl' (acc: r: acc + r.fanoutWidth) 0 planned;
    totalCost = budget - allocated.rem;
  in {
    inherit kind epoch budget totalCost totalCapacityBits totalFanout;
    nonInference = true;
    quotient = q.quotient;
    remainder = q.remainder;
    cassiniOk = q.cassini.ok;
    epochTerms = q.epochTerms;
    routes = planned;
  };

  heartbeatTable =
    kindIds
    |> map (k: {
      name = k;
      value = heartbeatFor {kind = k;};
    })
    |> builtins.listToAttrs;

  table =
    kindIds
    |> map (k: {
      name = k;
      value = forKind k;
    })
    |> builtins.listToAttrs;

  review = claim: let
    t =
      table.${claim.kind}
      or (throw "epistemics: unknown claim kind '${claim.kind}', known: ${lib.concatStringsSep ", " kindIds}");
  in
    t
    // {inherit (claim) text;}
    // (
      if !(claim ? evidence)
      then {}
      else if !(builtins.hasAttr claim.evidence evidence)
      then {
        evidence = {
          inherit (claim) evidence;
          ok = false;
          why = "unknown evidence tier; declared: ${lib.concatStringsSep ", " evidenceIds}";
        };
      }
      else {
        evidence = {
          inherit (claim) evidence;
          inherit (kinds.${claim.kind}) evidenceFloor;
          ok = carries claim.kind claim.evidence;
          promote = evidence.${claim.evidence}.promote;
        };
      }
    );

  samples = [
    {
      text = "btrfs scrub repairs from redundancy using checksums";
      kind = "software-behaviour";
    }
    {
      text = "niri reads ~/.config/niri/config.kdl";
      kind = "config-syntax";
    }
    {
      text = "WireGuard was merged in Linux 5.6";
      kind = "historical-fact";
    }
    {
      text = "the newest systemd release drops SysV init support";
      kind = "current-release";
    }
    {
      text = "a flat checkbox todo list is the lowest-friction capture layer";
      kind = "personal-method";
    }
    {
      text = "frieren runs the ZIM shelf";
      kind = "fleet-fact";
    }
  ];
in {
  inherit sources kinds judge table review samples sourceIds kindIds spend;
  inherit posture;
  inherit evidence evidenceIds noteClaims storeRoutes carries canCarry floorAxes;
  inherit standingPrior snrFor routeBandwidth shannonHartley routeSpeedRank heartbeatFor heartbeatTable;
  inherit overrides;
  # The precedence as a function: returns the ids still in force, overturned ones filtered out.
  inForce = ids: ids |> builtins.filter (id: !(overrides ? ${id}));
  overturnedBy = id: overrides.${id} or null;
  overturned = overrides |> builtins.attrNames;
  all = samples |> map review;
  # The resource ladder, independent of any claim: which transports exist, what
  # they spend, and whether they may be asked many times at once.
  routes = sources |> lib.mapAttrs (_: s: s.routes |> lib.mapAttrs (_: r: r));
  unsettleable = table |> builtins.attrValues |> builtins.filter (k: k.order == []) |> builtins.catAttrs "kind";
  # A kind that can be settled but whose answer has nowhere to live is researched
  # forever; this is empty by construction, and the check keeps it that way.
  persistable = table |> builtins.attrValues |> builtins.filter (k: k.persist == "") |> builtins.catAttrs "kind";
}

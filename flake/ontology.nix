{
  lib,
  epistemics ? import ./epistemics.nix {inherit lib;},
}: let
  tiers = epistemics.evidence |> lib.mapAttrs (_: e: e.rank);
  tierNotes = epistemics.evidence |> lib.mapAttrs (_: e: e.what);

  entities = {
    doc = {
      what = "a markdown page a person routes by: AGENTS.md, docs/, .agents/, taskfiles/, hosts/*/README.md";
      identity = "the repo-relative path; two pages are the same page only at the same path";
      member = "lib/knowledge-graph.nix docFiles";
      fields = ["label" "path" "cites"];
      claims = ["config-syntax" "decision" "definition" "fleet-fact" "historical-fact" "personal-method" "procedure" "software-behaviour"];
    };
    idea = {
      what = "an unfinished draft in ideas/, carrying frontmatter and nothing a reader routes by";
      identity = "the basename of the file, without .md";
      member = "lib/knowledge-graph.nix ideaFiles";
      fields = ["label" "path"];
      claims = [];
    };
    host = {
      what = "a machine the fleet builds, registered in inventory.toml";
      identity = "the inventory key, which is also the flake attribute name";
      member = "inventory.toml through lib/inventory.nix";
      fields = ["label" "status" "kind" "lan_ip"];
      claims = ["fleet-fact"];
    };
    module = {
      what = "a tracked .nix file, addressed by its path rather than by a registry name";
      identity = "the repo-relative path";
      member = "lib/nix-files.nix";
      fields = ["label" "path"];
      claims = ["fleet-fact"];
    };
    note = {
      what = "a decision, proposal, experiment, open item, handoff or reference in AGENTS.nix";
      identity = "the attrset key under notes, which the id grammar already constrains";
      member = "AGENTS.nix through lib/agents-notes.nix";
      fields = ["label" "path" "kind" "status" "claim"];
      claims = epistemics.noteClaims |> builtins.attrValues |> lib.unique;
    };
    policy = {
      what = "a rule a machine can check, declared in flake/policies.nix";
      identity = "the bare id, without the citing path and the #";
      member = "flake/policies.nix";
      fields = ["label" "path" "rule" "proof"];
      claims = ["decision"];
    };
    skill = {
      what = "an agent procedure in .agents/skills/<name>/SKILL.md";
      identity = "the directory name, which the frontmatter name must equal";
      member = "lib/skills.nix";
      fields = ["label" "description" "path" "tags" "cites"];
      claims = ["definition" "procedure" "software-behaviour"];
    };
    task = {
      what = "a thing a person runs: a name in taskfiles/*.yml that go-task exposes, with the description it prints";
      identity = "the full name you type after `task`, namespace included — `help`, `checks:host`";
      member = "flake/outputs.nix taskList: yq projects taskfiles/*.yml to JSON at eval, Nix reads the JSON";
      fields = ["label" "desc" "shard" "aliasOf"];
      claims = ["procedure"];
    };
    tag = {
      what = "a free label a skill declares";
      identity = "the label text itself";
      member = "lib/skills.nix byTag";
      fields = ["label"];
      claims = [];
    };
    service = {
      what = "a service a host declares in software.services: a name, the port it claims, and a note";
      identity = "host and name together — two hosts may run a service with the same name";
      member = "inventory.toml through lib/inventory.nix";
      fields = ["label" "host" "port" "note"];
      claims = ["fleet-fact"];
    };
    capability = {
      what = "a lane's declared provides — the intent kinds it may admit, the paths it may touch";
      identity = "the xs `source` string it posts turns under";
      member = "flake/intents.nix capabilities";
      fields = ["label" "provides"];
      claims = ["decision"];
    };
    intent = {
      what = "the request side of a turn arc: a subject, its kind, the paths it claimed, its outcome";
      identity = "the xs subject string, which is the arc's coordination key";
      member = "the xs turn log, projected from lib/agent-turns/turns.json";
      fields = ["label" "source" "outcome"];
      claims = ["model-label" "project-fact"];
    };
  };

  relations = {
    runs-on = {
      what = "a declared service runs on a host";
      from = ["service"];
      to = ["host"];
      evidence = "the host's software.services record in inventory.toml";
      tier = "asserted";
      cannot = "that the service is running or listening: checks:services:ports ties the port to prose, checks:ports proves a local listener";
    };
    about = {
      what = "a draft names the entity it is about";
      from = ["idea"];
      to = ["doc" "host" "skill"];
      evidence = "the `about` list of the draft frontmatter, filtered to ids that exist";
      tier = "asserted";
      cannot = "that the draft is agreed or delivered: status is the note's, not the edge's";
    };
    cites = {
      what = "a page or a skill cites a policy id instead of restating the rule";
      from = ["doc" "skill"];
      to = ["policy"];
      evidence = "`[[flake/policies.nix#<id>]]`, resolved against the ids flake/policies.nix declares";
      tier = "resolved";
      cannot = "that the citing page obeys the rule; the gate proves the citation, not the conduct";
    };
    derives = {
      what = "a note exists because of an earlier note: it grew out of it, closes it, or was inspired by it";
      from = ["note"];
      to = ["note"];
      evidence = "the `from` list of the note, filtered to note ids that exist";
      tier = "resolved";
      cannot = "causation or agreement: the author asserted the link, and the arrow only says which note came first";
    };
    imports = {
      what = "one Nix file imports another";
      from = ["module"];
      to = ["module"];
      evidence = "an import path in the source, resolved against the file walk in lib/nix-files.nix";
      tier = "extracted";
      cannot = "that the import is on an enabled host's path: the chain decides that, one host at a time";
    };
    mentions = {
      what = "an entity name appears in a page body";
      from = ["doc"];
      to = ["host" "skill"];
      evidence = "a token match on the entity name, split on non-name characters so devji is not dev";
      tier = "extracted";
      cannot = "an intent, a version, or that the page is about the entity; it is a place to look";
    };
    routes = {
      what = "a playbook row names the task that carries it out";
      from = ["doc" "skill"];
      to = ["task"];
      evidence = "a backticked command in a labelled references/playbooks.md row, whose first word names a declared task; the edge carries the row's label, and a row that writes a placeholder (`task infra:deploy:host:<h>`) names the wildcard task that serves it";
      tier = "resolved";
      cannot = "that the task still does what the row claims, or that the row's gate is the one that runs";
    };
    references = {
      what = "one page links to another";
      from = ["doc"];
      to = ["doc"];
      evidence = "an inline markdown link whose target resolves to a page in the doc set";
      tier = "resolved";
      cannot = "that the target was read, or that the sentence around the link is still true";
    };
    supersedes = {
      what = "a note replaces an earlier one, which stays in the record as SUPERSEDED";
      from = ["note"];
      to = ["note"];
      evidence = "the `supersedes` list of the replacement, gated to name a note marked SUPERSEDED";
      tier = "resolved";
      cannot = "that every other page already cites the replacement; retired prose may still link the old note";
    };
    tagged = {
      what = "a skill declares a tag";
      from = ["skill"];
      to = ["tag"];
      evidence = "the tags list of SKILL.md, parsed by lib/skills.nix";
      tier = "asserted";
      cannot = "that a skill sharing the tag is related, or that the tag names a topic anyone maintains";
    };
    serves = {
      what = "a capability lane posted the turns carrying an intent's subject";
      from = ["capability"];
      to = ["intent"];
      evidence = "the `source` field of turns carrying the subject, resolved against flake/intents.nix capabilities";
      tier = "resolved";
      cannot = "that the lane did the work or did it well — the outcome field is the arc's record, the edge only says whose name was on the posts";
    };
  };

  sinks = {
    "current-release" = {
      kind = "none";
      where = "nothing durable: a moving answer carries its date, not a corpus entry";
      why = "the answer is true for a day, so filing it would make a stale page authoritative";
      route = "web";
    };
    "personal-method" = {
      kind = "external";
      where = "every `## Claim` in ~/vaults/personal";
      why = "a method is a person's, and the vault that holds it is outside this repository";
      route = "vault-claims";
    };
    "project-fact" = {
      kind = "external";
      where = "every `## Claim` in ~/vaults/personal";
      why = "a fact about a project outside this tree has no node in this graph";
      route = "vault-claims";
    };
    "historical-fact" = {
      kind = "external";
      where = "the archive row in email_archive (by Message-ID) and the promoted zettel in ~/vaults/personal whose `source:` names it";
      why = "a communication is not a page in this repository: the mailbox holds the record and the zettel is the one distilled copy a person keeps, so no node here can stand for either";
      route = "email-archive";
    };
    "model-label" = {
      kind = "external";
      where = "the turn log (xs), with the label and its margin — never a fact";
      why = "a label is one model's opinion about one request, kept with its margin in the log";
      route = "jev-decide";
    };
  };

  entityIds = entities |> builtins.attrNames;
  relationIds = relations |> builtins.attrNames;

  idType = id: let
    parts = lib.splitString ":" id;
    head = parts |> builtins.head;
  in
    if builtins.length parts < 2
    then null
    else if entities |> builtins.hasAttr head
    then head
    else null;

  admit = edge: let
    rel = relations.${edge.type} or null;
    src = idType (edge.from or "");
    dst = idType (edge.to or "");
    recorded = edge.evidence or null;
    defaultTier =
      if rel == null
      then null
      else rel.tier;
    tier =
      if recorded == null
      then defaultTier
      else recorded;
    known = tier != null && (epistemics.evidence |> builtins.hasAttr tier);
    verdict = ok: why: {
      inherit (edge) from to type;
      inherit tier defaultTier recorded;
      producedBy =
        if known
        then epistemics.evidence.${tier}.producedBy
        else null;
      canSettle =
        if known
        then epistemics.canCarry tier
        else [];
      promote =
        if known
        then epistemics.evidence.${tier}.promote
        else null;
      inherit ok why;
    };
    suffix = lib.optionalString (recorded != null) " (recorded, over ${toString defaultTier})";
  in
    if rel == null
    then verdict false "no relation '${toString (edge.type or "")}' is declared"
    else if src == null || !(builtins.elem src rel.from)
    then verdict false "${toString src} is not a declared source of ${edge.type}"
    else if dst == null || !(builtins.elem dst rel.to)
    then verdict false "${toString dst} is not a declared target of ${edge.type}"
    else if !known
    then
      verdict false (
        if recorded == null
        then "relation '${edge.type}' declares no tier"
        else "the edge records evidence '${recorded}', which flake/epistemics.nix does not declare"
      )
    else if recorded != null && recorded != defaultTier && (edge.because or "") == ""
    then verdict false "the edge records '${recorded}' where ${edge.type} defaults to '${defaultTier}' — add `because`, or the recording is an opinion"
    else verdict true "${src} --${tier}--> ${dst}${suffix}";

  homes =
    entityIds
    |> lib.foldl' (
      acc: t:
        entities.${t}.claims
        |> lib.foldl' (a: k: a // {"${k}" = (a.${k} or []) ++ [t];}) acc
    ) {};

  stableKinds = epistemics.kindIds |> builtins.filter (k: epistemics.kinds.${k}.volatility == "stable");
  unhomed = stableKinds |> builtins.filter (k: !(homes |> builtins.hasAttr k) && !(sinks |> builtins.hasAttr k));
  sinkOnly = stableKinds |> builtins.filter (k: sinks |> builtins.hasAttr k) |> builtins.filter (k: !(homes |> builtins.hasAttr k));
  sinkIds = sinks |> builtins.attrNames;
  straySinks = sinkIds |> builtins.filter (k: !(epistemics.kindIds |> builtins.elem k));

  touches = t:
    relationIds |> builtins.filter (r: (relations.${r}.from |> builtins.elem t) || (relations.${r}.to |> builtins.elem t));

  weak = relationIds |> builtins.filter (r: relations.${r}.tier == "extracted");

  samples = [
    {
      type = "cites";
      from = "doc:AGENTS.md";
      to = "policy:agent-prose-budget";
    }
    {
      type = "mentions";
      from = "doc:MANUAL.md";
      to = "host:frieren";
    }
    {
      type = "references";
      from = "doc:AGENTS.md";
      to = "module:flake/nix-registry.nix";
    }
    {
      type = "derives";
      from = "note:epistemics-declared";
      to = "note:agent-prose-budget";
      evidence = "asserted";
      because = "a person wrote the lineage; the id lookup only proves it resolves";
    }
  ];
in {
  inherit entities relations tiers tierNotes sinks sinkIds entityIds relationIds homes stableKinds unhomed sinkOnly straySinks samples idType admit touches weak;
  inherit (epistemics) evidence;
  all = samples |> map admit;
  count = {
    entities = entityIds |> builtins.length;
    relations = relationIds |> builtins.length;
  };
}

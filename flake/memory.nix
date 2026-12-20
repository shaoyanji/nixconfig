# The fleet memory map as compiled data: one memory lane (`xs` turns), plus the
# read-only stores agents may look up. The host preamble restates the rule in
# prose; this is the machine-readable table the prose points at.
# `nix eval --json .#memoryLayers.layers | toon -e`.
{lib}: let
  layers = [
    {
      id = "xs";
      role = "memory-bus";
      store = "delphi xs store (append-only turns)";
      authority = "the single memory lane — what happened, claims, open work";
      access = "task agents:xs:list / task agents:xs:post";
    }
    {
      id = "notes";
      role = "lookup-design-record";
      store = "xs topic agent.notes (snapshot lib/agent-notes/notes.json)";
      authority = "design intent — repo decisions, proposals; never event memory";
      access = "task ops:notes / task ops:notes:add";
    }
    {
      id = "kg";
      role = "lookup-structure";
      store = ".#knowledgeGraph";
      authority = "what touches what — structural facts only";
      access = "task ops:kg";
    }
    {
      id = "qmd";
      role = "lookup-recall";
      store = "qmd index over docs + code";
      authority = "search hits — cites, never truth itself";
      access = "qmd";
    }
    {
      id = "vault";
      role = "lookup-personal-prose";
      store = "/Volumes/data/Obsidian-Git-Sync";
      authority = "personal zettels — never repo facts";
      access = "Obsidian-Git-Sync";
    }
    {
      id = "deep";
      role = "lookup-deep-consult";
      store = "mem0 + supermemory REST, keys in hermes.env";
      authority = "advisory recall — Jev-selected, never authority";
      access = "hermes.env";
    }
    {
      id = "ai-memory";
      role = "lookup-scratch";
      store = "wiki + SQLite, :49374 (no unit — cold start)";
      authority = "none — never authority for a repo fact";
      access = "pkgs.llm-agents.ai-memory";
    }
    {
      id = "persona";
      role = "lookup-boot-context";
      store = "modules/user/ai/hermes-persona/ -> ~/.hermes";
      authority = "session boot context — priming, not facts";
      access = "~/.hermes";
    }
  ];

  ids = map (l: l.id) layers;

  # Eval-time self-consistency: unique ids, exactly one memory bus, and every
  # row carries all fields.
  complete = l: (l ? id) && (l ? role) && (l ? store) && (l ? authority) && (l ? access);
  buses = builtins.filter (l: l.role == "memory-bus") layers;
in
  assert ids == lib.unique ids;
  assert builtins.length buses == 1; {
    inherit layers ids;
    complete = lib.all complete layers;
  }

# AGENTS.nix — the ontology of a turn and a note; instances live on xs (task ops:notes).
{
  schemaVersion = 2;

  # One turn is one crossing: claim -> work -> gate -> commit, ending in an outcome.
  turn = {
    topic = "agent.turns";
    kind = "turn";
    fields = [
      "id"
      "ts"
      "source"
      "kind"
      "subject"
      "action"
      "rationale"
      "base_commit"
      "branch"
      "files_changed"
      "commits"
      "claims"
      "outcome"
    ];
    required = ["id" "ts" "source" "kind" "subject" "action" "outcome"];
    subject = "<repo>:<task-id>";
    outcomes = ["done" "in_progress" "blocked" "failed"];
    outcomeRules = {
      done = "landed: name the commit and the gate";
      in_progress = "claim: the work is open";
      blocked = "one-line note after ': '";
      failed = "one-line note after ': '";
    };
    journey = ["claim" "work" "gate" "commit" "done"];
    limits = {
      bodyBytes = 16384;
      subject = 200;
      action = 500;
      rationale = 1000;
      outcome = 300;
      list = 100;
      listItem = 300;
    };
  };

  note = {
    topic = "agent.notes";
    id = "[a-z0-9][a-z0-9-]*";
    kinds = ["decision" "proposal" "open" "experiment" "handoff" "reference"];
    statuses = [
      "PROPOSED"
      "ACCEPTED"
      "IN FLIGHT"
      "DELIVERED"
      "CLOSED"
      "SUPERSEDED"
      "REJECTED"
      "BLOCKED"
      "OPEN"
    ];
    openStatuses = ["PROPOSED" "ACCEPTED" "IN FLIGHT" "BLOCKED" "OPEN"];
    priorities = ["P0" "P1" "P2" "P3" "P4" "P5" "P6"];
    summaryLimit = 400;
    bodyLines = {
      traceable = 30;
      leaf = 6;
    };
    refs = ["hosts" "modules" "tasks" "docs"];
    lineage = {
      edges = ["from" "supersedes"];
      peer = ["links"];
      derived = ["ancestors" "descendants" "replacedBy"];
    };
    claim = {
      decision = "decision";
      proposal = "decision";
      open = "project-fact";
      experiment = "project-fact";
      handoff = "procedure";
      reference = "definition";
    };
    fields = [
      "id"
      "ts"
      "source"
      "kind"
      "note"
      "title"
      "status"
      "priority"
      "date"
      "summary"
      "body"
      "refs"
      "links"
      "from"
      "supersedes"
    ];
    required = ["id" "ts" "source" "kind" "note" "title" "status" "summary" "body"];
    snapshot = "lib/agent-notes/notes.json";
  };
}

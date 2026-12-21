# AGENTS.nix — the ontology of a turn and a note; instances live on xs (task ops:notes).
{
  schemaVersion = 2;

  turn = {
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
  };
}

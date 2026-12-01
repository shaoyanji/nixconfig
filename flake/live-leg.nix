# flake/live-leg.nix — measurement events behind `.#liveLegCoverage`; gate `task checks:live-leg`.
# The leg (scripts/task/hm-unit-gate.sh) reads INSTALLED units, so only the host it runs on proves
# anything: from anywhere else it prints SKIP and exits 0 (see .agents/skills/checks/SKILL.md).
# A host with no entry here reads `unproven` through `.#liveLegCoverage.hosts`, never passing.
# A measurement naming no inventory.toml host throws; scripts/task/live-leg-check.sh judges the join.
# Procedure: `task checks:host HOST=<host>` on that host, then add its line below.
{inventory}: let
  inherit (inventory) hosts;

  measured = {
    delphi = {
      date = "2026-12-01";
      units = 13;
      line = "hm-unit-gate[live]: 13 unit file(s), 0 parse failure(s), 0 non-fatal warning(s)";
    };
    lumi = {
      date = "2026-12-01";
      units = 22;
      line = "hm-unit-gate[live]: 22 unit file(s), 0 parse failure(s), 0 non-fatal warning(s)";
    };
    frieren = {
      date = "2026-12-01";
      units = 20;
      warnings = 1;
      # 0 parse failures; 1 warning — orphan unit, scripts/task/xs-idle-watch.sh deleted in ef474ea4.
      line = "hm-unit-gate[live]: 20 unit file(s), 0 parse failure(s), 1 non-fatal warning(s)";
    };
  };

  declared = builtins.attrNames hosts;
  measuredNames = builtins.attrNames measured;

  # `.#liveLegCoverage` fails at eval on a stale or evidence-less row rather than reporting around it.
  unknown = builtins.filter (n: !(builtins.elem n declared)) measuredNames;
  incomplete =
    builtins.filter (
      n: (measured.${n}.units or null) == null || (measured.${n}.date or null) == null
    )
    measuredNames;

  row = name: let
    m = measured.${name} or null;
  in {
    state =
      if m == null
      then "unproven"
      else "measured";
    kind = hosts.${name}.kind or "";
    status = hosts.${name}.status or "";
    units =
      if m == null
      then null
      else m.units;
    date =
      if m == null
      then null
      else m.date;
    line =
      if m == null
      then null
      else m.line or "";
  };

  rows =
    builtins.listToAttrs
    (map (n: {
        name = n;
        value = row n;
      })
      declared);
  proven = builtins.filter (n: rows.${n}.state == "measured") declared;
  unproven = builtins.filter (n: rows.${n}.state == "unproven") declared;

  cell = v:
    if v == null
    then "-"
    else toString v;
in
  if unknown != []
  then throw "live-leg: measured host(s) not in inventory.toml: ${builtins.concatStringsSep ", " unknown}"
  else if incomplete != []
  then throw "live-leg: measurement without units/date: ${builtins.concatStringsSep ", " incomplete}"
  else {
    inherit measured;

    # One row per inventory.toml host, carrying the state `.#liveLegCoverage` decided.
    hosts = rows;

    # `.#liveLegCoverage.proven` is the measurement set the fleet declares; an unmeasured row cannot appear.
    inherit proven unproven;

    counts = {
      hosts = builtins.length declared;
      proven = builtins.length proven;
      unproven = builtins.length unproven;
    };

    # `.#liveLegCoverage.tsv`: state, host, kind, units, date — one line each for a console reader.
    tsv =
      builtins.concatStringsSep "" (map (n: "${rows.${n}.state}\t${n}\t${rows.${n}.kind}\t${cell rows.${n}.units}\t${cell rows.${n}.date}\n")
        declared);

    gate = "task checks:live-leg";
  }

# flake/bagua.nix — 8-bit Bagua oracle (flake/policies.nix × flake/epistemics.nix × flake/ontology.nix).
{
  lib,
  policies,
  epistemics,
  ontology,
  philosophy,
  agentsNotes,
}: let
  qh = import ../lib/quotient-hash.nix {inherit lib;};

  trigrams = {
    "0" = {
      code = 0;
      bits = "000";
      name = "kun";
      meaning = "ungrounded-prose";
    };
    "1" = {
      code = 1;
      bits = "001";
      name = "zhen";
      meaning = "epistemic-only";
    };
    "2" = {
      code = 2;
      bits = "010";
      name = "kan";
      meaning = "ontology-only";
    };
    "3" = {
      code = 3;
      bits = "011";
      name = "dui";
      meaning = "typed-claim";
    };
    "4" = {
      code = 4;
      bits = "100";
      name = "gen";
      meaning = "policy-boundary";
    };
    "5" = {
      code = 5;
      bits = "101";
      name = "li";
      meaning = "evidenced-policy";
    };
    "6" = {
      code = 6;
      bits = "110";
      name = "xun";
      meaning = "structural-policy";
    };
    "7" = {
      code = 7;
      bits = "111";
      name = "qian";
      meaning = "full-triad-oracle";
    };
  };

  evidenceRankOf = tier: let
    ids = epistemics.evidenceIds;
    indexed = lib.imap0 (i: name: {inherit i name;}) ids;
    hit = builtins.filter (x: x.name == tier) indexed;
  in
    if hit == []
    then 0
    else let
      idx = (builtins.head hit).i;
    in
      if idx > 7
      then 7
      else idx;

  oracleOf = {
    hasEpistemics ? false,
    hasOntology ? false,
    hasPolicy ? false,
    evidenceTier ? "",
    paretoParity ? true,
    holds ? true,
  }: let
    tCode =
      (
        if hasEpistemics
        then 1
        else 0
      )
      + (
        if hasOntology
        then 2
        else 0
      )
      + (
        if hasPolicy
        then 4
        else 0
      );
    eRank = evidenceRankOf evidenceTier;
    byte =
      tCode
      + (eRank * 8)
      + (
        if paretoParity
        then 64
        else 0
      )
      + (
        if holds
        then 128
        else 0
      );
    trig = trigrams.${toString tCode};
  in {
    inherit byte;
    trigram = trig.name;
    trigramCode = tCode;
    trigramBits = trig.bits;
    meaning = trig.meaning;
    evidenceRank = eRank;
    inherit paretoParity holds;
  };

  kindRanks =
    lib.genAttrs epistemics.kindIds (k: epistemics.routeSpeedRank k);
  allParityOk =
    builtins.all (k: kindRanks.${k}.parityOk) epistemics.kindIds;

  policyOracle =
    lib.mapAttrs (
      id: p: let
        holds = p.holds or false;
        oracle = oracleOf {
          hasEpistemics = true;
          hasOntology = ontology.entities ? policy;
          hasPolicy = true;
          evidenceTier = "eval";
          paretoParity = allParityOk;
          inherit holds;
        };
      in {
        inherit id holds;
        oracleByte = oracle.byte;
        trigram = oracle.trigram;
        trigramBits = oracle.trigramBits;
        meaning = oracle.meaning;
        evidenceTier = "eval";
        ontologyEntity = "policy";
        epistemicKind = "invariant";
      }
    )
    policies;

  noteOracle =
    lib.mapAttrs (
      id: n: let
        claimKind = epistemics.noteClaims.${n.kind or ""} or null;
        hasEp = claimKind != null && (epistemics.kinds ? ${claimKind});
        floorTier =
          if hasEp
          then epistemics.kinds.${claimKind}.evidenceFloor
          else "";
        hasOnt = ontology.entities ? note;
        hasPol =
          builtins.any (d: lib.hasInfix "policies" d) ((n.refs or {}).docs or [])
          || builtins.any (m: lib.hasInfix "policies" m) ((n.refs or {}).modules or []);
        holds = (n.status or "") != "REJECTED";
        oracle = oracleOf {
          hasEpistemics = hasEp;
          hasOntology = hasOnt;
          hasPolicy = hasPol;
          evidenceTier = floorTier;
          paretoParity =
            if hasEp
            then kindRanks.${claimKind}.parityOk
            else allParityOk;
          inherit holds;
        };
      in {
        inherit id;
        kind = n.kind or "";
        status = n.status or "";
        inherit claimKind;
        evidenceFloor = floorTier;
        oracleByte = oracle.byte;
        trigram = oracle.trigram;
        trigramBits = oracle.trigramBits;
      }
    )
    (agentsNotes.notes or {});

  policyIds = builtins.attrNames policyOracle;
  allPoliciesHold = builtins.all (id: policyOracle.${id}.holds) policyIds;
  heavenCount = lib.count (id: policyOracle.${id}.trigram == "qian") policyIds;

  oracleHash = builtins.hashString "sha256" (builtins.toJSON {
    policies = builtins.length policyIds;
    inherit allPoliciesHold heavenCount allParityOk;
    adoptedLenses = philosophy.adopted or [];
    kindHashes = lib.mapAttrs (_: r: r.benchmarkHash) kindRanks;
  });

  oracleQuotient = qh.epochQuotient {
    epoch = 1;
    key = oracleHash;
    digits = 4;
    remainderBits = 8;
  };
in {
  inherit
    trigrams
    oracleOf
    policyOracle
    noteOracle
    kindRanks
    allParityOk
    allPoliciesHold
    oracleHash
    oracleQuotient
    ;

  summary = {
    policyCount = builtins.length policyIds;
    noteCount = builtins.length (builtins.attrNames noteOracle);
    inherit heavenCount allPoliciesHold allParityOk oracleHash;
    oracleByteQuotient = oracleQuotient.remainder;
    adoptedLenses = philosophy.adopted or [];
  };

  toAgentsNotes = {
    inherit oracleHash allPoliciesHold allParityOk;
    trigramCounts = lib.genAttrs (map (k: trigrams.${k}.name) (builtins.attrNames trigrams)) (
      tName: lib.count (id: noteOracle.${id}.trigram == tName) (builtins.attrNames noteOracle)
    );
    notes = noteOracle;
  };
}

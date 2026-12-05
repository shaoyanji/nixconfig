# The mathematical lenses offered to the fleet, as data (v1.0.0rc). A lens is a
# candidate primitive with its evidence — adopted means a consumer shipped,
# deferred means the recorded measurement does not pay. Rationale: AGENTS.nix
# `intent-capability-spec`; reader `nix eval --json .#philosophy | toon -e`.
_: let
  lenses = {
    quotient-class = {
      lens = "quotient caching (equivalence-class keys): x ~ y iff canonical(x) == canonical(y), so two requests in one class share one slot";
      identity = "x ~ y iff canonical(x) == canonical(y)";
      claim = "two dispatches with the same kind over the same claims are one intent re-sent";
      status = "adopted";
      adoptedBy = "flake/intents.nix classOf via lib/quotient-hash.nix";
      basis = {
        note = "intent-capability-spec";
        evidence = "the steward re-sent the same dispatch five times in one session and the lane re-answered each — the class had no name until this";
      };
      revisit = "extends to build artifacts the day a build request carries an intent-shaped key";
    };
    zeckendorf-epoch = {
      lens = "Zeckendorf epoch — every n uniquely as non-consecutive Fibonacci terms — as an epoch-partitioned incremental cache (build-order/cache-block proxy)";
      claim = "doc-only kg misses can skip a full re-eval inside an epoch";
      status = "deferred";
      basis = {
        note = "kg-zeck-cache";
        instrument = "task checks:kg:zeck (stays green so re-measuring is one command)";
        measured = {
          incrementalMs = 589;
          headDiffMs = 562;
          warmHitMs = 761;
          baselineHitMs = 35;
        };
        gate = "flake/daemons.nix Kelly: require save > 0 and ev > 0";
        verdict = "fails save > 0 — 589 > 562 on the miss, 761 > 35 on the hit; no doc-only-miss fraction p clears it, so the opt-in stays opt-in";
        remeasured = {
          host = "frieren";
          date = "2026-11-26";
          incrementalMs = 882;
          headDiffMs = 2514;
          warmHitOneShotMs = 994;
          warmHitInProcessMs = 136;
          baselineHitMs = 175;
          verdict = "miss leg saves on frieren; hit leg still loses one-shot. ev turns on miss fraction ≥ ~33% — measured, not assumed";
        };
      };
      revisit = "the miss leg now pays on frieren: measure the real doc-only-miss fraction p; if p ≥ ~33% the Kelly gate clears and the opt-in becomes a candidate default";
    };
    cassini-checksum = {
      lens = "Cassini identity F(n-1)·F(n+1) − F(n)² = (−1)ⁿ — an O(1) checksum over any 3-window of a Fibonacci-partitioned epoch";
      claim = "an epoch-partitioned quotient table gains an O(1) triple integrity check in three multiplies";
      status = "adopted";
      adoptedBy = "lib/quotient-hash.nix epochQuotient / mkLazyIndex / mkEpochShards";
      basis = {
        note = "intent-capability-spec";
        instrument = "task checks:quotient-hash";
        verdict = "adopted alongside epochQuotient and mkLazyIndex — verified across indices 1..40 in pure Nix with zero binary rebuilds";
      };
      revisit = "extend to multi-epoch delta compaction when cross-epoch diffs land";
    };
    shannon-hartley-fanout = {
      lens = "Shannon-Hartley channel capacity C = B · log2(1 + S/N) paired with Kelly fraction f* = max(0, ev / save) for non-inference heartbeat fanout";
      identity = "C = B * log2(1 + p / (1 - p)); width = min(floor(budget / cost), ceil(C * f*))";
      claim = "a deterministic heartbeat can bound parallel non-inference probes by information gain per token without ever touching a metered inference route";
      status = "adopted";
      adoptedBy = "flake/epistemics.nix heartbeatFor via lib/quotient-hash.nix log2 and flake/daemons.nix kellyFraction";
      basis = {
        note = "epistemics-declared";
        instrument = "nix build -L --no-link .?submodules=1#checks.x86_64-linux.epistemics";
        verdict = "enforces nonInference=true (zero quota/paid/fanout=false routes) and Kelly refusal precedence over every claim kind";
      };
      revisit = "replace standing priors with measured settling rates in flake/epistemics.nix spend as unbiased turn-log samples accumulate";
    };
    shannon-hartley-pareto-rank = {
      lens = "Shannon-Hartley channel capacity C = B · log2(1 + S/N) as Pareto-efficient parity check for O(1) linear speed ranking, hashed for deterministic benchmarking";
      identity = "pareto(C, -latencyMs) ∧ linearRank = B·(1 + S/N)/latencyMs; hash = sha256(epoch:ranked)";
      claim = "linear rank orders candidates faster than transcendental log2 while preserving Pareto parity with Shannon-Hartley capacity, and hashing the ranked vector makes benchmark regressions O(1) to detect";
      status = "adopted";
      adoptedBy = "lib/quotient-hash.nix paretoParityRank and flake/epistemics.nix routeSpeedRank";
      basis = {
        note = "epistemics-declared";
        instrument = "bash tests/quotient-hash/run.sh";
        verdict = "verified Pareto dominance filtering, linear-vs-Shannon top-1 parity, and deterministic benchmarkHash sensitivity in pure Nix";
      };
      revisit = "feed live measured route latencies from fleet-sentinel into routeSpeedRank";
    };
    bagua-8bit-oracle = {
      lens = "8-bit Bagua oracle byte (3-bit trigram: epistemics × ontology × policy; 3-bit evidence rank; Pareto parity bit; holds bit) unifying policies into epistemics/ontology/evidence and flowing to AGENTS.nix";
      identity = "byte = trigram(0..7) + 8*evidenceRank(0..7) + 64*paretoParity + 128*holds ∈ [0, 255]";
      claim = "compressing policy + ontology + epistemic evidence into a single 8-bit oracle byte gives AGENTS.nix and callers a zero-prose mechanical truth code";
      status = "adopted";
      adoptedBy = "flake/bagua.nix -> flake/outputs.nix .#bagua and .#agentsNotes.bagua";
      basis = {
        note = "epistemics-declared";
        instrument = "nix eval --json .#bagua.summary";
        verdict = "all policies map to qian (111) with deterministic 8-bit oracle bytes and flow directly into .#agentsNotes.bagua";
      };
      revisit = "surface oracleByte drift in fleet-sentinel health checks";
    };
  };
  lensIds = builtins.attrNames lenses;

  adopted = lensIds |> builtins.filter (l: lenses.${l}.status == "adopted");
  deferred = lensIds |> builtins.filter (l: lenses.${l}.status == "deferred");
in {
  inherit lenses lensIds adopted deferred;
}

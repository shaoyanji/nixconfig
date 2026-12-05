let
  lib = import <nixpkgs/lib>;
  qh = import ../../lib/quotient-hash.nix {inherit lib;};

  nums = lib.range 1 5000;
  keys = map (n: "key-${toString n}") (lib.range 1 2000);
  terms = map qh.zeckendorf nums;
  idx = map qh.indicesOf nums;

  sumsOk = builtins.all (x: x) (lib.zipListsWith (n: z: qh.sum z == n) nums terms);

  nonAdjacentOk =
    builtins.all (i: (builtins.filter (d: d < 2) (lib.zipListsWith (a: b: a - b) i (lib.tail i))) == []) idx;

  distinct = builtins.length (lib.unique (map builtins.toJSON idx));
  uniqueOk = distinct == builtins.length nums;

  quotOk =
    builtins.all (x: x)
    (map (k: let
      z = qh.zeckendorfQuotient {key = k;};
      fs = qh.fibs z.fp;
    in
      z.terms
      != []
      && (builtins.head z.terms) + z.remainder == z.fp
      && builtins.elemAt fs (z.quotient - 1) == builtins.head z.terms)
    keys);

  classicCheck = map (k: let
    q = qh.quotientHash {
      key = k;
      digits = 4;
      remainderBits = 8;
    };
  in
    q.quotient < 256 && q.quotient * 256 + q.remainder == q.fp && q.remainder < 256)
  keys;
  classicOk = builtins.all (x: x) classicCheck;

  buckets = builtins.foldl' (acc: k: let
    q = qh.quotientHash {
      key = k;
      digits = 4;
      remainderBits = 8;
    };
    name = toString q.quotient;
  in
    acc
    // {
      ${name} = (acc.${name} or 0) + 1;
    }) {}
  keys;
  bucketCount = builtins.length (builtins.attrNames buckets);
  maxLoad = builtins.foldl' (m: v:
    if v > m
    then v
    else m)
  0 (builtins.attrValues buckets);
  bucketSpace = qh.pow2 (16 - 8);
  balanceOk = bucketCount >= 250 && maxLoad <= 25;

  classes = builtins.foldl' (acc: k: let
    c = toString (qh.zeckendorfQuotient {key = k;}).quotient;
  in
    acc
    // {
      ${c} = (acc.${c} or 0) + 1;
    }) {}
  keys;

  moved =
    builtins.length
    (builtins.filter (x: x)
      (map (n: let
        a = qh.quotientHash {
          key = "avalanche-${toString n}";
          remainderBits = 8;
        };
        b = qh.quotientHash {
          key = "avalanche-${toString n}!";
          remainderBits = 8;
        };
      in
        a.quotient != b.quotient)
      (lib.range 1 200)));
  avalancheOk = moved >= 180;

  cassiniOk = builtins.all (n: (qh.cassiniCheck n).ok) (lib.range 1 40);

  approxEq = a: b: let
    d = a - b;
    ad =
      if d < 0.0
      then -d
      else d;
  in
    ad < 1.0e-5;
  log2Ok =
    approxEq (qh.log2 1.0) 0.0
    && approxEq (qh.log2 2.0) 1.0
    && approxEq (qh.log2 8.0) 3.0
    && approxEq (qh.log2 0.5) (-1.0)
    && approxEq (qh.log2 10.0) 3.321928;

  epochMove = let
    e1 = qh.epochQuotient {
      epoch = 1;
      key = "host:frieren";
      digits = 4;
      remainderBits = 8;
    };
    e2 = qh.epochQuotient {
      epoch = 2;
      key = "host:frieren";
      digits = 4;
      remainderBits = 8;
    };
  in
    e1.cassini.ok && e2.cassini.ok && e1.fp != e2.fp;

  lazyIndexOk = let
    sampleItems = map (k: {
      id = k;
      val = k;
    }) (lib.take 200 keys);
    idxObj = qh.mkLazyIndex {
      epoch = 5;
      items = sampleItems;
    };
    found = qh.lookup {
      index = idxObj;
      key = "key-42";
    };
    missed = qh.lookup {
      index = idxObj;
      key = "key-does-not-exist";
    };
    lazyShards = qh.mkEpochShards {
      epoch = 5;
      shardCount = 8;
      shardFn = i:
        if i == 3
        then "ok-3"
        else throw "forced unqueried shard ${toString i}";
    };
  in
    idxObj.cassini.ok
    && builtins.length found.hits == 1
    && (builtins.head found.hits).id == "key-42"
    && missed.hits == []
    && lazyShards.shards."3" == "ok-3";

  paretoParityRankOk = let
    sample = [
      {
        id = "harmonia-lan";
        bandwidth = 4.0;
        snr = 9.0;
        latencyMs = 2.0;
      }
      {
        id = "cachix-wan";
        bandwidth = 2.0;
        snr = 4.0;
        latencyMs = 25.0;
      }
      {
        id = "dominated-slow";
        bandwidth = 1.0;
        snr = 2.0;
        latencyMs = 50.0;
      }
      {
        id = "high-cap-batch";
        bandwidth = 6.0;
        snr = 15.0;
        latencyMs = 20.0;
      }
    ];
    r1 = qh.paretoParityRank {
      items = sample;
      epoch = 3;
    };
    r2 = qh.paretoParityRank {
      items = sample;
      epoch = 3;
    };
    r3 = qh.paretoParityRank {
      items = map (x:
        if x.id == "harmonia-lan"
        then x // {latencyMs = 4.0;}
        else x)
      sample;
      epoch = 3;
    };
    frontierIds = map (x: x.id) r1.frontier;
  in
    r1.parityOk
    && r1.topLinearId == "harmonia-lan"
    && builtins.elem "harmonia-lan" frontierIds
    && builtins.elem "high-cap-batch" frontierIds
    && !(builtins.elem "dominated-slow" frontierIds)
    && r1.benchmarkHash == r2.benchmarkHash
    && r1.benchmarkHash != r3.benchmarkHash
    && r1.benchmarkQuotient.cassini.ok;

  checks = {
    zeckendorfSums = sumsOk;
    noAdjacentTerms = nonAdjacentOk;
    uniqueRepresentation = uniqueOk;
    quotientReconstructs = quotOk;
    classicSplitReconstructs = classicOk;
    classicBucketsBalanced = balanceOk;
    avalancheMovesBucket = avalancheOk;
    cassiniIdentity = cassiniOk;
    log2Accurate = log2Ok;
    epochQuotientSeparates = epochMove;
    lazyIndexAndShards = lazyIndexOk;
    paretoParityRank = paretoParityRankOk;
  };

  failures = builtins.attrNames (lib.filterAttrs (_: v: v != true) checks);
in {
  ok = failures == [];
  inherit failures checks;
  stats = {
    numbers = builtins.length nums;
    keys = builtins.length keys;
    distinctRepresentations = distinct;
    classicBucketSpace = bucketSpace;
    classicBuckets = bucketCount;
    classicMaxLoad = maxLoad;
    avalancheMoved = moved;
    zeckendorfClasses = builtins.length (builtins.attrNames classes);
    classHistogram = classes;
    sample = qh.zeckendorfQuotient {key = "hello";};
  };
}

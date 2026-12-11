{lib}: let
  fibs = n: let
    go = a: b:
      if a > n
      then []
      else [a] ++ go b (a + b);
  in
    go 1 2;

  largestFib = n: let
    fs = fibs n;
  in
    lib.last fs;

  zeckendorf = n: let
    go = m: acc:
      if m < 1
      then acc
      else let
        f = largestFib m;
      in
        go (m - f) (acc ++ [f]);
  in
    go n [];

  fibIndex = fs: term:
    lib.findFirst (i: builtins.elemAt fs (i - 1) == term) (throw "fibIndex: ${toString term} not in the series") (lib.range 1 (builtins.length fs));

  indicesOf = n: let
    fs = fibs n;
  in
    n |> zeckendorf |> map (fibIndex fs);

  pattern = n: let
    fs = n |> fibs |> lib.reverseList;
    chosen = n |> zeckendorf;
  in
    fs
    |> lib.concatMapStrings (f:
      if chosen |> builtins.elem f
      then "1"
      else "0");

  sum = xs: xs |> builtins.foldl' (a: b: a + b) 0;

  hexInt = hex: "v = 0x${hex}" |> builtins.fromTOML |> builtins.getAttr "v";

  hashInt = {
    algorithm ? "sha256",
    digits ? 15,
  }: key: key |> builtins.hashString algorithm |> builtins.substring 0 digits |> hexInt;

  fingerprint = hashInt {};

  pow2 = e: e |> lib.range 1 |> builtins.foldl' (acc: _: acc * 2) 1;

  quotientHash = {
    key,
    digits ? 15,
    remainderBits ? 8,
  }: let
    fp = key |> hashInt {inherit digits;};
    m = pow2 remainderBits;
    quotient = builtins.div fp m;
  in {
    inherit fp quotient;
    remainder = fp - quotient * m;
  };

  zeckendorfQuotient = {key}: let
    fp = fingerprint key;
    terms = zeckendorf fp;
  in
    if terms == []
    then {
      inherit fp terms;
      quotient = 0;
      remainder = 0;
      indices = [];
      pattern = "";
    }
    else let
      idx = indicesOf fp;
    in {
      inherit fp terms;
      quotient = idx |> builtins.head;
      remainder = fp - (terms |> builtins.head);
      indices = idx;
      pattern = pattern fp;
    };
  fibAt = n: let
    go = i: a: b:
      if i == 0
      then a
      else go (i - 1) b (a + b);
  in
    if n < 0
    then throw "fibAt: negative index ${toString n}"
    else go n 0 1;

  cassiniCheck = n: let
    prev = fibAt (n - 1);
    curr = fibAt n;
    next = fibAt (n + 1);
    lhs = prev * next - curr * curr;
    rhs =
      if (n - (builtins.div n 2) * 2) == 0
      then 1
      else -1;
  in {
    inherit n prev curr next lhs rhs;
    ok = lhs == rhs;
  };

  log2 = x: let
    xf = x * 1.0;
    ln2 = 0.6931471805599453;
    reduce = v: k:
      if v >= 2.0
      then reduce (v / 2.0) (k + 1)
      else if v < 1.0
      then reduce (v * 2.0) (k - 1)
      else {
        m = v;
        inherit k;
      };
    r = reduce xf 0;
    t = (r.m - 1.0) / (r.m + 1.0);
    t2 = t * t;
    t3 = t * t2;
    t5 = t3 * t2;
    t7 = t5 * t2;
    t9 = t7 * t2;
    t11 = t9 * t2;
    t13 = t11 * t2;
    lnm = 2.0 * (t + t3 / 3.0 + t5 / 5.0 + t7 / 7.0 + t9 / 9.0 + t11 / 11.0 + t13 / 13.0);
  in
    if xf <= 0.0
    then throw "log2: input must be positive"
    else (r.k * 1.0) + (lnm / ln2);

  epochQuotient = {
    epoch ? 1,
    key,
    digits ? 15,
    remainderBits ? 8,
  }: let
    scopedKey = "e${toString epoch}:${key}";
    q = quotientHash {
      key = scopedKey;
      inherit digits remainderBits;
    };
    cassiniIdx =
      if epoch < 1
      then 1
      else if epoch > 45
      then 45
      else epoch;
  in {
    inherit epoch key scopedKey;
    inherit (q) fp quotient remainder;
    epochTerms = zeckendorf epoch;
    epochIndices = indicesOf epoch;
    epochPattern = pattern epoch;
    cassini = cassiniCheck cassiniIdx;
  };

  mkLazyIndex = {
    epoch ? 1,
    items,
    keyOf ? (x: x.id),
    digits ? 4,
    remainderBits ? 8,
  }: let
    bucketSpace = pow2 (digits * 4 - remainderBits);
    cassiniIdx =
      if epoch < 1
      then 1
      else if epoch > 45
      then 45
      else epoch;
    bucketOf = k:
      toString
      (epochQuotient {
        inherit epoch digits remainderBits;
        key = k;
      }).quotient;
    grouped = builtins.groupBy (item: bucketOf (keyOf item)) items;
  in {
    inherit epoch digits remainderBits bucketSpace bucketOf;
    cassini = cassiniCheck cassiniIdx;
    buckets =
      builtins.genList (i: let
        k = toString i;
      in {
        name = k;
        value = grouped.${k} or [];
      })
      bucketSpace
      |> builtins.listToAttrs;
  };

  mkEpochShards = {
    epoch ? 1,
    shardCount ? 256,
    shardFn,
  }: let
    cassiniIdx =
      if epoch < 1
      then 1
      else if epoch > 45
      then 45
      else epoch;
  in {
    inherit epoch shardCount;
    cassini = cassiniCheck cassiniIdx;
    shards =
      lib.range 0 (shardCount - 1)
      |> map (i: {
        name = toString i;
        value = shardFn i;
      })
      |> builtins.listToAttrs;
  };

  lookup = {
    index,
    key,
  }: let
    q = index.bucketOf key;
    bucket = index.buckets.${q} or [];
    hits = builtins.filter (item: (item.id or "") == key) bucket;
  in {
    inherit key hits;
    epoch = index.epoch;
    quotient = q;
    bucketSize = builtins.length bucket;
  };

  shannonCapacity = {
    bandwidth,
    snr,
  }:
    if bandwidth <= 0.0 || snr <= 0.0
    then 0.0
    else (bandwidth * 1.0) * log2 (1.0 + (snr * 1.0));

  linearRankScore = {
    bandwidth,
    snr,
    latencyMs ? 1.0,
  }: let
    lat =
      if latencyMs <= 0.0
      then 1.0
      else latencyMs * 1.0;
  in
    if bandwidth <= 0.0 || snr <= 0.0
    then 0.0
    else ((bandwidth * 1.0) * (1.0 + (snr * 1.0))) / lat;

  paretoParityRank = {
    items,
    epoch ? 1,
  }: let
    scored =
      map (it: let
        bw = (it.bandwidth or 1.0) * 1.0;
        snr = (it.snr or 1.0) * 1.0;
        lat =
          if (it.latencyMs or 1.0) <= 0.0
          then 1.0
          else (it.latencyMs or 1.0) * 1.0;
        cBits = shannonCapacity {
          bandwidth = bw;
          inherit snr;
        };
        lin = linearRankScore {
          bandwidth = bw;
          inherit snr;
          latencyMs = lat;
        };
      in {
        id = it.id;
        bandwidth = bw;
        inherit snr;
        latencyMs = lat;
        shannonBits = cBits;
        capacityPerMs = cBits / lat;
        linearScore = lin;
      })
      items;

    isDominated = x:
      builtins.any (
        y:
          y.id
          != x.id
          && y.shannonBits >= x.shannonBits
          && y.latencyMs <= x.latencyMs
          && (y.shannonBits > x.shannonBits || y.latencyMs < x.latencyMs)
      )
      scored;

    annotated = map (x:
      x
      // {
        paretoEfficient = !(isDominated x);
      })
    scored;

    linearRanked =
      builtins.sort (
        a: b:
          if a.linearScore != b.linearScore
          then a.linearScore > b.linearScore
          else a.id < b.id
      )
      annotated;

    shannonRanked =
      builtins.sort (
        a: b:
          if a.capacityPerMs != b.capacityPerMs
          then a.capacityPerMs > b.capacityPerMs
          else a.id < b.id
      )
      annotated;

    frontier = builtins.filter (x: x.paretoEfficient) linearRanked;
    topLinear =
      if linearRanked == []
      then null
      else builtins.head linearRanked;
    topShannon =
      if shannonRanked == []
      then null
      else builtins.head shannonRanked;
    parityOk = topLinear == null || topLinear.paretoEfficient;

    canonical =
      builtins.toJSON
      <| map (x: {
        inherit (x) id paretoEfficient;
        c = builtins.floor (x.shannonBits * 1000.0);
        l = builtins.floor (x.linearScore * 1000.0);
        t = builtins.floor (x.latencyMs * 1000.0);
      })
      linearRanked;
    benchmarkHash = builtins.hashString "sha256" "e${toString epoch}:${canonical}";
    benchmarkQuotient = epochQuotient {
      inherit epoch;
      key = benchmarkHash;
      digits = 4;
      remainderBits = 8;
    };
  in {
    inherit epoch linearRanked shannonRanked frontier parityOk benchmarkHash benchmarkQuotient;
    topLinearId =
      if topLinear == null
      then null
      else topLinear.id;
    topShannonId =
      if topShannon == null
      then null
      else topShannon.id;
  };
in {
  inherit
    fibs
    fibAt
    cassiniCheck
    log2
    largestFib
    zeckendorf
    indicesOf
    pattern
    fingerprint
    hashInt
    sum
    pow2
    quotientHash
    zeckendorfQuotient
    epochQuotient
    mkLazyIndex
    mkEpochShards
    lookup
    shannonCapacity
    linearRankScore
    paretoParityRank
    ;
}

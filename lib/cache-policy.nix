# One cache decision per host in one file.
# Derives cache tier from inventory: LAN (harmonia), WAN (cachix), or CI anchor.
{lib}: let
  # URL + public key per cache, in lib/cache-registry.nix — the same file flake.nix
  # imports for its nixConfig. This file owns the per-host DECISION (which caches,
  # in what order); that one owns the addresses.
  registry = (import ./cache-registry.nix).caches;
  qh = import ./quotient-hash.nix {inherit lib;};

  cachePriors = {
    harmonia = {
      bandwidth = 10.0;
      snr = 15.0;
      latencyMs = 2.0;
    };
    cachix = {
      bandwidth = 6.0;
      snr = 12.0;
      latencyMs = 18.0;
    };
    edge = {
      bandwidth = 5.0;
      snr = 9.0;
      latencyMs = 22.0;
    };
    nixos = {
      bandwidth = 8.0;
      snr = 14.0;
      latencyMs = 25.0;
    };
    numtide = {
      bandwidth = 4.0;
      snr = 8.0;
      latencyMs = 35.0;
    };
    nixosCuda = {
      bandwidth = 4.0;
      snr = 7.0;
      latencyMs = 40.0;
    };
    nixCommunity = {
      bandwidth = 4.0;
      snr = 7.0;
      latencyMs = 45.0;
    };
    nixGaming = {
      bandwidth = 3.0;
      snr = 5.0;
      latencyMs = 55.0;
    };
    determinate = {
      bandwidth = 3.0;
      snr = 6.0;
      latencyMs = 50.0;
    };
  };

  cacheSpeedRank = qh.paretoParityRank {
    items = map (id:
      {inherit id;}
      // (cachePriors.${
          id
        } or {
          bandwidth = 2.0;
          snr = 3.0;
          latencyMs = 80.0;
        }))
    lanOrder;
  };

  taskSubstituters = {
    lan = urlOf lanOrder;
    wan = urlOf wanOrder;
  };

  urlOf = names: map (n: registry.${n}.url) names;
  keysOf = names: map (n: registry.${n}.key) names;

  # `edge` sits immediately after `cachix` in both orders: the bucket is the
  # buffer for what cachix cannot hold, so a cachix hit always wins and the last
  # WAN tier is asked before the community/upstream ones. The overlap is empty by
  # construction anyway — `dev:nixcache:push` refuses to upload a path that
  # cachix or cache.nixos.org already has.
  lanOrder = ["harmonia" "cachix" "edge" "nixos" "numtide" "nixosCuda" "nixCommunity" "nixGaming" "determinate"];
  wanOrder = ["cachix" "edge" "nixos" "numtide" "nixosCuda" "nixCommunity" "determinate" "nixGaming"];

  # Two caches are declared by modules this tree imports, not by the list above:
  # nixpkgs' `nix` module appends cache.nixos.org with `mkAfter` on every host,
  # and `modules/global/determinate-nix.nix` declares DN's cache because DN's
  # binaries are not on cache.nixos.org. A host that also listed them got each
  # URL twice in `nix.conf` — invisible, and a second owner for one address.
  # They stay in the orders for VERIFICATION, which asks "could this path be
  # fetched" and must not care who declares the substituter.
  platformAppended = ["nixos" "determinate"];
  ownOrder = order: order |> builtins.filter (n: !(platformAppended |> builtins.elem n));

  # A `key = null` entry mirrors another cache and reuses its key, so the key list
  # is deduplicated rather than repeating frieren.lan-1 for the tailnet mirror.
  allKeys = registry |> lib.attrNames |> keysOf |> builtins.filter (k: k != null) |> lib.unique;

  # A host's policy. `category` is the only input, and it is the inventory's fact,
  # not a judgement made again in a script.
  forHost = host: let
    cloud = (host.category or "") == "cloud";
    # LAN first for a LAN host (gigabit, no WAN cost); never for a cloud host.
    available =
      if cloud
      then wanOrder
      else lanOrder;
  in {
    tier =
      if cloud
      then "wan"
      else "lan";
    substituters = available |> ownOrder |> urlOf;
    trustedSubstituters = registry |> lib.attrNames |> urlOf;
    trustedKeys = allKeys;
    # Where this host's closure is expected to be warmed, and by whom.
    warmOn =
      if cloud
      then "cachix"
      else "harmonia";
    # A cloud host is not a warm target for the NAS: GitHub's runner builds it
    # and pushes to cachix, which the cloud host can reach directly.
    warmableLocally = !cloud;
    verifyStores =
      (
        if cloud
        then wanOrder
        else ["harmonia" "cachix"]
      )
      |> urlOf;
    # The cache a deploy on this host may pull a closure from.
    deployStores =
      (
        if cloud
        then wanOrder
        else ["harmonia"] ++ wanOrder
      )
      |> urlOf;
  };
in {
  inherit registry forHost lanOrder wanOrder platformAppended cacheSpeedRank taskSubstituters;

  # Convenience for callers holding the whole inventory.
  forHosts = hosts: hosts |> lib.mapAttrs (_: forHost);
}

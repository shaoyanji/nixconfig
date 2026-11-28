# Real drift, not a synthetic case: the live note's shape, where `refs` closes
# with `};` before the `body` starts. The extraction in
# scripts/task/egress-identity-check.sh stopped at that first nested close, so
# the body — the only place an address is ever written — was never scanned and
# a note printing 79.215.107.59 in its prose read clean.
{
  egress-architecture = {
    title = "Egress is one broker on delphi, three lane exits";
    kind = "reference";
    refs = {
      hosts = ["delphi" "frieren" "lumi"];
      modules = ["modules/services/fetch-broker.nix"];
      docs = ["docs/media-relay.md"];
    };
    body = ''
      **Latency (2026-11-28, delphi:8469, five probes, cache off).** Warm p50:
      `bulk` 138 ms, `us` 194, `local` 159 — and each exit is its own lane:
      92.5.115.103 delphi, 93.127.139.146 lumi:8470, 79.215.107.59 frieren:8471.
    '';
  };
}

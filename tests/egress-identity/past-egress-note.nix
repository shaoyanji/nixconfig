# Real drift, not a synthetic case: the `egress-architecture` note body as it
# stood at 4e699181, one commit before the correction. The `local` address it
# records (79.215.107.59) had already rotated to 93.217.87.153, which is the
# failure `checks:egress:identity` exists to catch.
{
  egress-architecture = {
    body = ''
      **Latency (2026-11-28, delphi:8469, five probes, cache off).** Warm p50:
      `bulk` 138 ms, `us` 194, `local` 159 — and each exit IP is its own lane:
      92.5.115.103 delphi, 93.127.139.146 lumi:8470, 79.215.107.59 frieren:8471.
    '';
  };
}

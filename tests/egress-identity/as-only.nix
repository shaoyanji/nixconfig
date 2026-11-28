# Positive control: the same note after the correction names the AS and keeps
# only loopback — which the gate must accept.
{
  egress-architecture = {
    body = ''
      **Policy.** `local` serves the render door at 127.0.0.1:3002, a loopback
      the `local` proxy resolves on frieren.

      **Latency (2026-11-28, delphi:8469, 5 probes, cache off).** p50:
      `bulk` 138 ms, `us` 194, `local` 159. Lanes are ASes: delphi AS31898
      Oracle Frankfurt, lumi AS401479 Database Mart KC, frieren AS3320 Telekom
      Waldkirch.
    '';
  };
}

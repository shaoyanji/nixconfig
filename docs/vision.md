# Fleet vision memo: faster builds, durable access

Status: draft. This supersedes the [original control-plane vision](./history/control-plane-vision.md).
Its main architectural choice landed: Nix compiles fleet facts into static docs,
and a separate Go service handles live tasks. The next goal is to make a routine
change quick to build, predictable to activate, and reachable without an operator
standing by to reauthenticate an unattended host.

## Objectives for the next iteration

| Objective | What counts as progress |
| :--- | :--- |
| Spend less time evaluating. | Record wall time and peak RSS on the same commit and runner before and after each change, separating cold and warm runs. Use the median of three runs per case on frieren's x86_64 and delphi's aarch64 runner shapes. Target at least 15% less warm evaluation time with no increase in peak RSS or loss of assertions. |
| Build once, fetch the exact closure. | Sample five routine updates on each runner shape. Record the exact ref, paths and bytes substituted per cache, local builds, and time to validated activation. Target five out of five delphi updates with zero local builds and at least 95% of transferred closure bytes substituted on the LAN sample. Fail rather than compile on a cache-only target. |
| Keep unattended hosts reachable. | Start with one trusted unattended node, then record every in-scope node in the rollout. After one controlled restart per node, verify the same device ID and address, the expected route approvals, and one successful in-scope noninteractive SSH session. Do not widen SSH eligibility or disable key expiry on personal devices as part of the rollout. |

## Order of work

1. **Make the common CI path cheaper.** Keep the exact pushed ref for cache
   warming and the separate one-host assertions. Leave the checkout-versus-ref
   derivation comparison available for diagnosis, not on every build. Verify
   that the closure is servable before advancing a cache-only deployment ref.
2. **Measure the cache tiers before tuning them.** Keep Harmonia on LAN, Cachix
   for WAN, and the R2 edge as overflow. Compare hits, signature refusals and
   transfer time using the [CI pipeline](./ci-pipeline.md) and
   [edge cache runbook](./nix-cache-edge.md). Do not change order or add build
   capacity to cover a source-ref or trust mismatch.
3. **Treat enrollment, key expiry, SSH checks and route approval separately.**
   Preserve device identity and use the [Tailnet runbook](./tailnet.md) for
   existing devices. Test access and fallback paths before moving on to the
   next host.

## Keep what works

Inventory and module data remain the source of fleet facts. The static
[site and task runner](./control-plane-architecture.md) stay separate; no
per-request flake evaluation. Keep remote closure inspection on the store DB
and use the native local tool where it is already useful. Keep the MicroVM
canary for bounded experiments. Defer a federated manifest, a replacement
dashboard and more production MicroVMs until a second consumer, an operator
workflow or a measured resource problem justifies them.

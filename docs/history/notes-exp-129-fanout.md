# exp-129 — host closure fanout measurement (moved from AGENTS.nix, 2026-12-18)

Superseded narrative, kept for provenance. Nothing here is current truth.

**Question.** Split a host closure into an invariant core and per-feature deltas?
The numeration system is a red herring: a cryptographic hash avalanches
regardless, so the split has to be structural (which key is hashed) and the
invariant half must be a *content* address.

**The fanout measurement, 2026-12-05 (xs exp-129-fanout-devin).** Cut one
feature's import line out of hosts/delphi/configuration.nix in a scratch
copy — nothing else, because both registries guard on option presence, so
the removal evals clean with zero sibling edits. Baseline: 19.8 s eval,
19,148 drvs. paperless cut: 21.4 s, 17,187 drvs. Two readings:
- structural: -1,961 drvs = 10.2% of the toplevel graph from ONE 108-line
  feature (the OCR/document cone) — the exit question is answered, and at
  least one feature owns far more than a rounding error.
- eval-cost: invariant within noise (the +1.6 s is cold cache on the
  scratch path) — instantiation does not partition per feature, so the
  ~30 s-per-feature verdict stands and a per-feature eval gate is dead.
Probe mechanics for a repeat: a plain directory copy rejects
`?submodules=1` (path: URLs have no such parameter); the scratch needs
git init plus one commit to resolve as a git flake.

**Prior measurements, kept.** Toplevel cost 2026-11-19: 19,034 drvs,
28-29 s and 3.0 GiB peak. Removal is not a list operation — feature files
are `imports` inside configuration.nix, and `disabledModules` is a no-op
even with the exact key from the module graph (`extendModules` returns a
byte-identical drv) — the import rewrite is the only probe shape.
Removability was paid for in the registries: a row exists only while the
option does (`lib.optionalAttrs (lib.hasAttr …`). Early cutoff, measured:
two derivations, identical output, different env — distinct drv hashes
(54j0…, 85i2…), one output (wsapf…); the dependent resolves to the same
output (kzp6…) and is not rebuilt.

# Fixture citation page — positive and negative controls for the citation gate.

Positive controls, must resolve and therefore never appear in the convicted
list: `task fan:speed` (exact wildcard arity against `fan:*`) and `task fine`
(an exact flattened name).

Negative controls, each must be convicted exactly once: `task fan:one:two` is
the wrong arity for `fan:*` (two segments against one star), `task notfan:x`
merely contains the `fan:` substring without being the wildcard's child (the
exact-parity regression), and `task ghost:nowhere` names nothing at all.

Shell examples must also resolve, including placeholders.

```bash
task fan:<speed>
task ghost:example
```

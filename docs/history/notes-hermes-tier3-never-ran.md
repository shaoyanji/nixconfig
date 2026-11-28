# The cascade's Tier 3 never ran — a flag in the wrong parser

Archived from the `AGENTS.nix` note `hermes-tier3-never-ran` (kind experiment, status DELIVERED, dated 2026-11-05), moved here on 2026-11-28 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

Tier 3 logged the same WARN line as a tier that was never needed, so nothing
showed it had never made a model call.

**Wrong form.** Both host cascades ran `hermes -q "$prompt" --oneshot`; the
top-level parser has no `-q`, so hermes exited 2 ("is not a `hermes` command")
before any call. Measured on 0.22.5, trivial prompt, frieren: old form exit 2
in 0.0 s; `hermes chat -q … --oneshot` exit 0 in 30.3 s; `… -Q --run-budget
600` exit 0 in 21.4 s. Fixed Tier 3 ran end to end in 33.4 s.

**Deployed 2026-11-06.** frieren `infra:rebuild:nixos` (08:34, runner
`j3v4h1…` line 87) and delphi `nixos-rebuild switch --refresh --flake
github:shaoyanji/nixconfig#delphi` (08:23, runner `51gy7r…` line 78). Live
Tier 3 on delphi: exit 0 in 20 s, produced `TIER3_LIVE_OK`. delphi's deploy
ran that command by hand because `activate-host.sh` gates on the *toplevel*
being in a substituter and nothing caches a cloud host's own toplevel.

**Two more bugs surfaced on the way.** `hermes-env-sync` could not create
`~/.hermes/.env` from scratch — `grep -oE … file` exits 1 on no match and
`pipefail` made that the whole diff's status — which failed home-manager
activation on delphi (`4/NOPERMISSION`); `92b200e6` fixes that plus a swapped
`comm` (added and dropped printed the same list) and two `NR == FNR` guards.
The triage counters had the same shape (`grep … | wc -l || echo 0`, `||`
binding to `wc`), now `( … || true) | wc -l`.

**Gate.** `task checks:hermes` fails any top-level call site using a flag
`hermes --help` does not publish (it caught both hosts before the fix), the
gateway's `needs_attention`, rendered-env KEY NAMES against `.env`, and
`hermes doctor` on the persona config — 5 s, no model call, no ssh.

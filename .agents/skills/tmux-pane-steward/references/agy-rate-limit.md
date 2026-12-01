# agy on the free tier: the 429 and the account-route relaunch

`agy` on the free Gemini tier (`agy-gemini`, `modelProvider=gemini`) hits ~20
requests/day and answers 429 with an hours-long retry. Restart it on the account
route — the plain binary without `--settings`, authenticated through
`~/.gemini/antigravity-cli/antigravity-oauth-token`, at
`/nix/store/<hash>-antigravity-cli-<ver>/bin/agy`.

Only at a clean prompt in a confirmed-wedged pane; never Ctrl+C a working pane
(it aborts the turn and can drop the session), and say so in the xs turn when a
window had to be killed. The relaunch must show the account model (`Gemini 3.8
Flash`), not the free-tier one. If the user says "back off", leave it idle and
move the workload.

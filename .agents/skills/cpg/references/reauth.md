# re-auth — reviving a dead cpg session

Referenced from `SKILL.md` § Before any lane. Measured 2026-11-29 on frieren
then delphi.

A dead session means clerk answers 401 to the touch, the mint and `cpg usage` —
the keepalive cannot resurrect it, and neither can `cpg refresh`. `chatplayground-go
login` is not required: its stealth runner is Windows-only and absent here, and
the harvest below is what the login does anyway. The account password is in sops
(`apikeys.yaml` `CHATPLAYGROUND.PASSWORD`); never print it.

1. `nix shell nixpkgs#chromium` is unnecessary — `agent-browser` (full AI tier)
   is enough. `agent-browser open https://web.chatplayground.ai`.
2. Sign in with the email (`jisifu@gmail.com`) and the sops password. If it ever
   fails, the reset lane needs no credential: `Forgot password?` → clerk emails
   a six-digit code whose subject IS the code → `himalaya envelope list -a
   jisifu -s 2` reads it → set a new password (24 random chars) and store it
   with `sops set …apikeys.yaml '["CHATPLAYGROUND"]' '{"PASSWORD": "…"}'`.
3. Signed in, harvest the durable cookie. `__client` is not on the page domain —
   `agent-browser open https://clerk.chatplayground.ai/v1/client`, then
   `agent-browser cookies get`: take `__client` (518 chars) and `__client_uat`.
   The session id is the `sid` claim of the `__session` JWT (or the
   `clerk_active_context` cookie on the page domain, `sess_…`). That cookie
   carries a trailing colon: strip it, or the mint below answers 404.
4. Prove the mint: POST `…/v1/client/sessions/<sid>/tokens`, body `{}`, header
   `Cookie: __client=<cc>; __client_uat=<uat>` — 200 with a `jwt` means the
   session is real; a 404 is the trailing colon, not a dead session. The
   `__session` browser cookie alone does NOT mint: it is itself the 60 s token
   and expires mid-harvest (measured).
5. Write `~/.chatplayground/auth.json` (0600): `{sessionId, clientCookie,
   sessionCookie: <jwt>, token: <jwt>, updatedAt: <ms epoch>, user: {sub}}`.
   `cpg status --json` must read `authenticated: true` and `cpg usage --json`
   must answer the counters; status-true with usage-401 is not yet a verdict —
   one `cpg refresh` settles it (delphi's mint was 200 while usage waited).
6. `agent-browser close`. Delete every scratch file that touched the cookie or
   password; none of them belongs in /tmp longer than the harvest.

Trap measured the same day: `chatplayground-go login --help` treats `--help` as
a literal token and overwrites `token`/`sessionCookie` with it — never probe
this CLI's login with flags.

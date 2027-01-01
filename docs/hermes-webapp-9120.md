# Hermes Webapp on 9120 (issue 72)

Status: config and tailnet mounts landed for delphi and frieren on 2026-12-28;
per-host Nous OAuth registration and mobile sign-in are the remaining operator step.

## Why

The gateway serves the Webapp on `127.0.0.1:9120` for Hermes Mobile and browsers,
signed in with Nous Portal OAuth. The legacy `hermes dashboard` on `127.0.0.1:9119`
(tailnet `:8473`, generated basic-auth password in
`~/.local/state/hermes-dashboard/dashboard.env`) is deprecated upstream. Keeping
9119 alive is harmless during the transition; 9120 is the mobile path.

## What changed

- `modules/user/ai/hermes-persona/config.yaml`: `webapp` block (`enabled: true`,
  `host: 127.0.0.1`, `port: 9120`). Shared by both hosts, so `public_url` is set
  only in each host's live `~/.hermes/config.yaml`.
- `modules/profiles/hermes.nix`: `profiles.hermes.webapp.servePort` option,
  assertion, and `services.servicePortal.mounts.hermes-webapp` proxying tailnet
  HTTPS to `http://127.0.0.1:9120`.
- `hosts/delphi/configuration.nix` and `hosts/frieren/configuration.nix`:
  `webapp.servePort = 8476` (next free tailnet port on both hosts; 8472 API,
  8473 legacy dashboard, 8475 A2A).

## Sops token gateway entries (no new secret required)

The Webapp's Nous OAuth client is **not** a SOPS secret. `hermes webapp register
--public-url <url>` writes `~/.hermes/webapp/sign-in-registration.json` under the
gateway home (0600), and `hermes auth add nous` keeps the Nous device-code token
in `~/.hermes/auth.json`. Neither file belongs in `modules/secrets` or git; keep
each host's `telegramSecret` (`delphi-telegram`, `hermes`) as is.

Entries in `ai-services-shared-env` (SOPS `sops.secrets`, rendered to
`/run/secrets/rendered/hermes.env` then `~/.hermes/.env` via `hermes.env` template):
- `NEON_AI_GATEWAY_TOKEN` and `NEON_AI_GATEWAY_BASE_URL` — added 2026-12-23 for
  the Neon AI gateway fallback lane in `config.yaml`; unchanged by this migration.
- `OPENCLAW_GATEWAY_TOKEN` — legacy OpenClaw gateway token still present in the
  SOPS blob, unreferenced by any nixconfig file; not used by the Webapp. Leave it
  until the operator retires it, so no SOPS edit is needed to log in on mobile.

## Per-host activation (delphi, frieren)

1. Seed the live config if it still lacks `webapp:` (the persona seed copies only
   when `~/.hermes/config.yaml` is missing or a symlink):
   `hermes config set webapp.enabled true`, `hermes config set webapp.host 127.0.0.1`,
   `hermes config set webapp.port 9120`,
   `hermes config set webapp.public_url https://<host>.cloudforest-kardashev.ts.net:8476`.
2. `hermes auth add nous` (interactive Nous Portal sign-in; `hermes portal info`
   already reports logged in on both hosts).
3. `hermes webapp register --public-url https://<host>.cloudforest-kardashev.ts.net:8476`
   (writes the Webapp OAuth client registration and `webapp.public_url`).
4. `hermes gateway restart --detach`, then `hermes webapp --status` should print
   `Serving at http://127.0.0.1:9120`.
5. Confirm `hermes-mobile-app-connector` in `hermes plugins list` for push
   notifications.
6. Phone: Tailscale connected, Hermes Mobile → "Connect to a Self-Hosted Server"
   → Direct → `https://<host>.cloudforest-kardashev.ts.net:8476` → Nous sign-in.

## The port-443 decision

Hermes Mobile prefers a URL with no port (443), but `services.servicePortal.mounts`
asserts `m.port != 80 && m.port != 443` because nginx owns `0.0.0.0:443` on both
delphi and frieren for public ACME vhosts. `tailscale serve --https=443` cannot
bind while nginx holds `0.0.0.0:443`. Options: test whether the app accepts
`:8476` (no host change), or narrow nginx to the LAN/loopback address and give
`tailscale serve` the tailnet IP on 443 (operator decision — affects public
TLS ingress, not made here). Use `tailscale serve`, never `tailscale funnel`,
and never put Cloudflare Access in front.

## Verify

`hermes webapp --status`, `curl -sS -I http://127.0.0.1:9120/`,
`tailscale serve status | grep 8476`, and a portal sign-in from the phone.

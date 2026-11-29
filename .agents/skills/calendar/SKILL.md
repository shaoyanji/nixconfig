---
name: calendar
description: "Google → vdirsyncer → khal → notification. scripts/calendar-auth.sh fetch pulls a live OAuth token from a fleet peer (one shot, no browser); consent is the fallback. Covers the token gate and DMS toasts."
version: 0.3.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [calendar, khal, vdirsyncer, oauth2, libnotify, dms, calcom]
    related_skills: [google-drive, infra]
---

# calendar — Google → vdirsyncer → khal → notification

Declared in `modules/calendar.nix`, imported by `modules/env.nix`. Google CalDAV
(`caldav.googleapis.com`) → `vdirsyncer` writes `.ics` into
`~/.local/share/calendars/google/` → `khal` reads them → `calendar-notify` polls
`khal list now 15m` and raises a libnotify toast, which DMS shows in its
notification center. A second account, `personal`, has the same shape against
the self-hosted Radicale on delphi — see § Radicale below.

| | |
| :--- | :--- |
| Token cache | `~/.config/vdirsyncer/google_token` |
| Client id / secret | sops plane: `googleDrive.clientId` / `.clientSecret`, declared as `sops.secrets.gdrive_client_{id,secret}` — vdirsyncer's `clientIdCommand`/`clientSecretCommand` are `cat` of the rendered secret |
| Default calendar | `Primary` |
| Sync timer | `vdirsyncer.timer`, `frequency = "*:0/15"` |
| Notify timer | `calendar-notify.timer`, `OnCalendar = "*:0/5"`, oneshot — exists only on a generation that declares a compositor |

## The self-hosted calendar (Radicale on delphi)

`accounts.calendar.accounts.radicale` is the client half — named for the server,
because an account and its only collection both called `personal` collide in khal
and the calendar surfaces as `personal1`.

| | |
| :--- | :--- |
| URL | `https://delphi.cloudforest-kardashev.ts.net:8457/` (tailnet only; loopback 5232) |
| User / password | the fleet user; password `radicale/password` in sops, the same value the host renders into its htpasswd |
| Collection | `personal`, seeded by the Radicale unit's preStart, so the principal is never empty |
| Local copy | `~/.local/share/calendars/radicale/personal/` via `vdirsyncer-personal.timer` every 15 min |
| Phone | DAVx5: the URL above, same user and password; no public origin, so the phone must be on the tailnet |
| Gate | `task checks:caldav` — PROPFIND, then write, read back and delete a probe event |

Two units, not one: `vdirsyncer` gates Google on `…/google_token` (un-consented
hosts skip, not fail), `vdirsyncer-personal` carries Radicale behind the sops
password; one shared gate would starve a self-hosted-only host.

khal keeps `default_calendar = "Primary"` (Google), so ask for the self-hosted one
explicitly: `khal list -a personal today 7d`. khal only sees what vdirsyncer last
wrote — `vdirsyncer sync calendar_radicale` is the immediate form (the pair is
`calendar_<account>`: home-manager's naming, not the account's).

## The commands

```bash
scripts/calendar-auth.sh fetch      # pull a live token from a fleet peer — one shot, no browser
scripts/calendar-auth.sh verify     # sync now, then show what khal can see
scripts/calendar-auth.sh auth       # fetch first; interactive consent only when no peer answers
task checks:gcal                    # is the credential alive? one token exchange, no calendar traffic
```

**A dead token is a fetch, not a consent.** A refresh token binds to the OAuth
client, and the client pair is the same sops plane fleet-wide, so a token minted
on any host refreshes on every host. `fetch` asks each host in `CAL_TOKEN_PEERS`
(default `devji@delphi.bountystash.com`, the door that answers unattended:
tailnet names demand a Tailscale-SSH browser check) for
`~/.config/vdirsyncer/google_token` over BatchMode ssh, installs it 0600, runs
discovery and `verify`. `auth` runs it first, always; consent starts only when
every peer is empty — frieren recovered ~2 s after `fetch` where the browser
driver could not reach Google sign-in.

The consent step is why a script remains: `vdirsyncer discover` keeps its
callback server alive **only while it runs**, so the browser step happens inside
that window, and the token file appearing is the success signal — not the exit
code. The callback is `http://127.0.0.1:<port>` on the host, an ephemeral port
(8080 is `pihole-FTL` on frieren) that `scripts/calendar-auth.sh` parses from the
OAuth URL. From another machine, approve the URL then either paste the failed
`?state=…&code=…` redirect back into the script, or hold the port open with
`ssh -N -L <port>:127.0.0.1:<port> <host>`.

`verify` separates two failures that share an exit code: an auth rejection
(`invalid_grant`, `403 accessNotConfigured`) is fatal and named, while a
per-item error is warned about and the rest of the sync still counts.

**Known skipped item:** `WEBEX-MEETING%2BCENTER-6.0418931-1376670602.ics` on the
`jisifu` gmail account — Google's multiget returns no properties for that href, so
vdirsyncer raises `NotFound` every run. One event, not a failure; `verify` lists it
under `skipped`.

## What decides whether it runs (no host lists)

Two declarative gates, both owned by the config rather than by a hostname:

- **Sync** — the credentials are declared (sops, above); the OAuth **token** is
  state, so `vdirsyncer.service` carries
  `ConditionPathExists=$XDG_CONFIG_HOME/vdirsyncer/google_token`. Absent, the
  service is skipped (not failed): finishing consent starts sync with no config
  change. This replaced a condition on `~/.config/rclone/rclone.conf`, which named
  rclone's file rather than what sync needs.
- **Notify** — `calendar-notify.{service,timer}` are `mkIf`
  `osConfig.programs.niri.enable`, so a headless generation (frieren's boot
  default) has no such unit while its `desktop` specialisation and every desktop
  host do. The unit carries the same token condition: khal has data only after a
  sync.

The compositor side of that contract lives in `modules/user/desktop/niri.nix`:
niri's `spawn-at-startup` runs `systemctl --user import-environment WAYLAND_DISPLAY`
and starts `graphical-session.target`, which is what pulls in every
`WantedBy=graphical-session.target` session unit.

## Daily use

```bash
vdirsyncer sync                                  # immediate sync, no waiting for the timer
systemctl --user start calendar-notify.service   # one-shot probe of the next 15 min
systemctl --user status calendar-notify.timer
khal list today 7d                               # agenda; `ikhal` is the TUI
khal new 2026-10-20 14:00 15:00 "Team Meeting" :: Discuss project roadmap
```

The notifier deduplicates through `$XDG_RUNTIME_DIR/calendar-notified.cache`, and
writes an event there **only when `notify-send` succeeded**: a failed send (no
session bus, no daemon) is retried on the next tick instead of swallowed for the
day. There is no display test in the script — the unit's existence is the test.

To prove DMS rendering, bypass the notifier:

```bash
notify-send --app-name="Calendar" --urgency=normal \
  --icon="calendar-symbolic" --category="appointment" \
  "Calendar Test" "Meeting starts at 17:30 (Simulated)"
```

## The Cal.com booking surface (`task cal:*`)

**khal** is the calendar: what is on it, from Google through vdirsyncer. **Cal.com**
is the booking surface in front of it — event types, free slots, and who booked
under which uid — so a question about a booking is not a khal question.

```bash
task cal:events                          # slugs and ids of the page's event types
task cal:slots EVENT=15min DAYS=5        # public: no key, no account
task cal:list STATUS=upcoming LIMIT=10   # uids, attendee, start
task cal:book EVENT=15min START='2026-11-10 14:30' \
  NAME='…' ADDR='…'                     # prints the plan; needs YES=1 to send
task cal:cancel UID=<uid> REASON='…'     # same gate
task cal:reschedule UID=<uid> START='…'  # same gate
```

The three writes send an invitation and touch the real calendar, so the task
prints what it will do and stops until `YES=1` — the `confirm-before-destructive`
policy, since `POST /v2/bookings` is a public endpoint by design.

The attendee address is `ADDR`, not `EMAIL`: this Taskfile's root variables own
`EMAIL`, and a root variable wins over the command line.

Each endpoint pins its own `cal-api-version` — `2024-06-14` event types,
`2024-09-04` slots, `2026-05-01` bookings, `2026-02-25` the writes; one shared
constant changes response shapes silently.

The account reads need `caldotcom` from the secrets plane, declared only where
the `agent-backend` trait is set (frieren, delphi). `cal:slots` works anywhere:
its `.md` document on the public page names the event id.

## When the calendar is out of reach

khal only knows what vdirsyncer last wrote. Reach for `task cal:slots` and
`task cal:list` first; failing that, ask the Cal.ai assistant at
`mattji@my.cal.ai` (`user.calEmail` in `modules/global/user.nix`) naming the
window. Draft with `himalaya message write`; nothing here sends.

## Troubleshooting

- **403 accessNotConfigured** — the Google Cloud project lacks the CalDAV API
  (`caldav.googleapis.com`); the OAuth grant is fine, the API is not enabled.
- **Nothing appears after a sync** — check `khal list` sees the collection before
  blaming the timer: `vdirsyncer` writes files whether or not khal indexed them.
- **Expired token** — `scripts/calendar-auth.sh auth` (or plain `fetch`); it
  pulls a peer's token first, so consent only runs when the whole fleet is dead.
  Nothing else needs editing, because the client pair comes from the sops
  plane. Two kinds look identical from the journal and have different cures:
  - `refresh_token_expires_in` present in the token file means the consent
    granted *time-based* access and the token was born dead (52 seconds, once);
    re-approve choosing permanent access. The script refuses this at consent
    time now.
  - an OAuth app whose publishing status is **Testing** caps every refresh token
    at 7 days, so re-consent buys a week. Publish the consent screen.
- **Google escalates to an image CAPTCHA, and that is the real ceiling.**
  `scripts/task/gcal-consent.sh` earned it after ~six automated attempts:
  *"enter the characters you see in the image"* clears with neither a password nor
  a passkey, and retrying is what earns it. The driver stops on first sight (exit
  4) and on a cycling flow (exit 6). Run it with a human present, or make the
  passkey path win so the password page is never reached (`CAL_PASSKEY_FILE`).
- **A passkey cannot be typed, but it can be imported.**
  `scripts/task/passkey-probe.sh` registers a credential on a CDP virtual
  authenticator, exports its PKCS8 key, installs it into a second empty
  authenticator and signs there; `--from-vault FILE` takes the Bitwarden
  `fido2Credentials` shape, which is why `scripts/task/passkey-fetch.sh` uses
  bitwarden-cli (`cloak` is TOTP-only, rbw `--raw` has no fido2 credentials). The
  RP ID must be a domain — `127.0.0.1` is refused, use `localhost`.
- **Headless re-consent works, but only with a display.** `agent-browser` and
  `chromium --headless=new` are refused at the password step; the same binary on a
  live display is accepted, driven by CDP over `node`. The driver prefers an
  answering `DISPLAY` and falls back to nix-warmed `xvfb-run` (a cold resolve once
  outlived the 30 s page-target wait). Keep the profile at
  `~/.local/state/cdp-prof-headed` so the next consent skips login and the phone
  tap; that path produced a **permanent** grant where the paste exchange produced
  604799 s.

Truth: `modules/calendar.nix` — the option surface; this page is the procedure.

# EXP-124 design

## Option shape

```nix
fleet.exposure.<name> = {
  enable = true;
  guest = "192.168.83.11";
  port = 8082;
  transport = "http";          # "http" | "ssh"
  path = "/microvm/stirling";  # leading slash, no trailing slash
  audience = "tailnet";        # "tailnet" | "public" | "cert-only", no default
  title = "..."; description = "...";
  readTimeout = null; maxBody = null;
};
fleet.edge.tailnetHost = "<name>.<tailnet>";
fleet.edge.gate = "<nginx allow/deny lines>";
```

The edge host sets `tailnetHost` and `gate` once. `gate` is the host's existing `tailnetOnly` string, so the allow-list has one copy.

## Layout

| Path | Role |
| :--- | :--- |
| `modules/services/fleet-exposure.nix` | options, assertions, `fleet.edge.compiled` |
| `hosts/delphi/configuration.nix` | imports the module, declares rows, merges `compiled.locations.*` into the two vhosts |
| `taskfiles/edge.yml` | `edge:verify` (task 6) |

`fleet.edge.compiled` is read-only. It holds `locations.tailnet`, `locations.public`, `cards`, `docsRows`, `verify`.

## Derivation, per artifact

| Artifact | Derived from | v1 |
| :--- | :--- | :--- |
| nginx location and gate | `path`, `guest`, `port`, `audience`, `gate` | wired for http |
| public redirect | `audience == tailnet`, `tailnetHost`, `path` | wired for http |
| `data/services.json` card | `title`, `description`, `audience`, tailnet URL | emitted as `compiled.cards`, unwired |
| docs row | all five fields | emitted as `compiled.docsRows`, unwired |
| socket unit (`systemd-socket-proxyd`) | `transport == ssh`, `guest`, `port` | unwired; `ssh` rows fail an assertion |
| sshd `Match` and principals file | `transport == ssh`, `audience` | unwired; same assertion |

For `audience = tailnet` the tailnet vhost gets the proxy location with the gate and the public vhost gets the 302. For `public` both vhosts get the ungated proxy. An exact `= <path>` location returns 301 to `<path>/` on the tailnet vhost.

`compiled.verify` lists, per row, the probe path and the expected status for the public host, the spoofed host and the tailnet.

## Stirling in v1

delphi runs Stirling natively (`services.stirling-pdf`, portal mount 8445), and `microvmGuest.stirling` is `null` because the A1 host has no KVM. The row therefore sets `enable = microvmGuest.stirling != null`. Today it is disabled and the vhosts are byte-identical to before. When the flag flips, the row compiles the locations that two hand-written bindings used to produce.

One change appears at that point. The old code built `"/microvm/stirling//"` from a path with a trailing slash. The row stores the path without one, so the location and the upstream become `/microvm/stirling/`. Check that Stirling's base path agrees before enabling.

## Not in v1

- Compiling `transport = ssh`: socket unit, `Match User`, principals file. The repo has no `systemd-socket-proxyd` for the deck's 2222 listener to lift from (only `modules/services/qwen-tts.nix` uses that program), so that unit is new work, not a move.
- The deck row.
- Feeding `compiled.cards` to the service portal and `compiled.docsRows` to the docs generator.
- `edge:verify` and the gatus check.
- Enforcing statement 11 in code. Both frieren and delphi use `192.168.83.0/24` on `brlan`, so an address prefix cannot tell the two apart. The host that imports the module is the only guard today.
- `cert-only` for http.

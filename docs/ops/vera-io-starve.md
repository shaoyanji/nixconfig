# Vera io-starve — the direct ssh failure is starvation, not network

Measured 2026-12-10 ~12:30 UTC from delphi during `nixconfig:vera-io-starve-1210`.
Vera is the fleet's LiveTerminal VPS (4 vCPU, 8 GiB RAM, 20 GiB root) — browser
host and offload sandbox. This page is the forensic record and the smallest-fix
proposal. Nothing was killed; kills wait for operator approval.

## Proof the direct path fails — intermittently

Two probes thirty seconds apart:

```
ssh dev@100.114.16.46  →  DIRECT-SSH-OK          (first probe answers)
ssh dev@100.114.16.46  →  Connection timed out   (immediate follow-up)
```

while the same minute:

```
ssh vera               →  answers, load 15.88    (the lumi/lt.internal proxy path)
```

`tailscale status` on delphi shows vera relayed through `hel`, not direct. The
tailscale path dies first because tailscaled on vera is itself a userspace
process starving with everything else; the LiveTerminal proxy reaches sshd
through infrastructure vera does not host. The failure is real but intermittent
by nature: it is a starving box, not a dead one — which is exactly why a pane
target can measure green one minute and red the next.

## The holders, named

Load average **15.88 / 11.21 / 12.94 on 4 vCPU**. Memory: 8,124 MB total,
**243 MB available, zero swap** (no swap device at all).

D-state (uninterruptible IO sleep), `ps` snapshot:

| process | pid | note |
| :--- | ---: | :--- |
| `.freebuff-wrapp` | 165334 | also the single largest RAM holder |
| `chrome` ×5+ | 173656, 1849195, 3503871, 3517031, 3522633 … | the agent-browser army |

RAM top, same snapshot:

| process | RSS |
| :--- | ---: |
| `.freebuff-wrapp` (pid 165334) | **1,069 MB** |
| chrome collective (several pids) | ~1.5–2 GB (520 + 309 + 247 + 149 + …) |
| `npm` (pid 1605490) | 187 MB |
| `free-pi` (pid 1605600) | 184 MB |

Pressure stall information, the decisive lines:

```
io     some avg10=97.84  avg60=83.84  avg300=67.97
memory some avg10=25.26  avg60=21.47  avg300=15.55
```

IO pressure at **98% over the last ten seconds**, 84% over the minute. No OOM
kills readable in the unprivileged dmesg — the box does not kill, it grinds.

## The mechanism

Zero swap is the amplifier. With no swap device, memory pressure has exactly
one release valve: evict page cache, then refault it back from disk on the next
touch. The working set (freebuff + the chrome army + the node pair, ~4 GB
resident against ~6.5 GB usable after the kernel) sits close enough to the
ceiling that every large allocation starts an eviction cascade; the refaults
hammer the 20 GB virtio root, IO wait stacks processes into D-state, and
userspace services — sshd on the tailscale path, tailscaled itself — starve
in bursts. The intermittency is the pressure oscillating around the threshold,
which matches the probe pattern exactly.

## The smallest fix — proposed, not applied

**zram swap, ~4 GB, compressed.** It is the smallest change that breaks the
spiral because it attacks the mechanism rather than a symptom:

- memory pressure gains a release valve that is not the root disk, so the
  eviction cascade stops converting straight into IO wait;
- it needs **no disk space** — important because the root device is 20 GB and
  the host's own notes already warn it fills;
- it kills nothing and unplans nothing: freebuff, the browsers and the offload
  work all keep their state.

Expected shape: `zramctl` or systemd-zram-generator, `zram-size = ram / 2`,
`compression-algorithm = zstd`. Ubuntu carries the generator as a package; this
is a two-command operator act, not a fleet rebuild.

What this does not fix: the box is oversubscribed by design. freebuff plus a
chrome army plus the node toolchain on 8 GB will pressure again the next time
several lanes land at once — the zram device turns death-spiral into slowdown,
which is the difference between a degraded pane and a missing one. The honest
follow-up is a workload conversation (which lanes may run on vera concurrently,
and whether the browser army needs a cap), and any kill or cgroup confinement
of the named processes is the operator's call, per the lane.

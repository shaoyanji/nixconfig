# eisen's RX 5700 is off the PCIe bus

Archived from the `AGENTS.nix` note `open-eisen-gpu-off-bus` (kind open, status DELIVERED, dated 2026-10-19), moved here on 2026-11-30 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

Healthy in the 2026-10-18 21:31 boot (`amdgpu 3.64.0`, DCN 2.0, 6 planes, fb0,
50 min of greetd/gamescope) and gone from 2026-10-19 13:43 onward: firmware never
enumerates `0000:05:00.0`, the x16 root port `0000:00:02.0` is not exposed,
`/sys/class/drm` holds only `version`, `amdgpu` logs only `Topology: Add CPU node`.

Not OOM and not the build: no `Out of memory`/`oom-kill` line since 2026-10-18
20:00, and the desktop ran until the poweroff. `max-jobs = 8` is live now.

`pci rescan` and a link retrain fail, and the x16 port has no hotplug slot
(`Slot-`), so there is no software power cycle: the link is `Width x0` /
`PresDet-`. Recovery is physical — PSU power off (standby keeps the rail
latched), check the 8-pin PCIe power, reseat the card. That cold cycle at
16:43 brought `05:00.0` back, amdgpu initialised, `/dev/dri/card1` returned,
greetd started gamescope and Steam. Re-run the Kolibri benchmark afterwards:
`--n-gpu-layers 99` was inert (llvmpipe) while the card was gone.

Recurred on the 2026-10-22 21:32 boot after 22 h in S5 (again not a cold cycle).
The x16 port moved to `0000:00:03.0`, still `LnkSta Width x0` / `DLActive-`, and
the NIC renumbered `09:00.0 enp9s0` → `06:00.0 enp6s0`, so the name-keyed WoL
declaration matched nothing (`Wake-on: d`). Same chain: greetd's `steam`
autologin dies on gamescope `Failed to initialize Vulkan` with llvmpipe only,
the greeter exits, Steam never listens, Steam Link gets no discovery reply —
UDP/27036 arrivals were still counted, so the network path was never at fault.

The same PSU cold cycle recovered it at 21:53 (rescan did nothing): `05:00.0` as
NAVI10, `card1` + `HDMI-A-1` at 1920x1080, `RADV NAVI10`, Steam on UDP/TCP 27036,
and the NIC back at `enp9s0` so `Wake-on: g` re-applied.

# EXP-124: the public edge is a registry

Status: proposed, P1. Source: xs note `exp-124`. Edge host: delphi.

## Terms

- Row: one entry of `fleet.exposure.<name>`, with `guest`, `port`, `transport`, `path`, `audience`.
- Edge: the nginx vhosts, sshd and socket units on the host that imports `services.fleet-exposure`.
- Public side: a client that reaches the edge through its public IP. Tailnet side: a client on 100.64.0.0/10.
- Spoofed Host: a request from the public side that sets `Host` to the tailnet name.

## One row, six artifacts

1. The edge shall compile each enabled row into six artifacts and no others: the nginx location with its gate, the socket unit, the sshd `Match` block with its principals file, the public redirect, the `data/services.json` card, and the docs row.
2. The edge shall take every decision about who may reach a row from `audience`. No artifact shall carry a second copy of that decision.
3. The edge shall emit nothing for a row whose `enable` is false.
4. Deleting a row shall remove every artifact it produced, and `systemctl --diff` between the two generations shall show only that row's units.

## Audience

5. `tailnet`: the tailnet vhost shall gate the location with the host's allow-list, and the public vhost shall answer 302 to the tailnet URL for the row path with and without the trailing slash.
6. `public`: both vhosts shall proxy the location without a gate.
7. `cert-only`: for an ssh hop the edge shall accept only a login that presents an SSH-CA certificate whose principal is in the row's principals file. No http compilation exists for `cert-only` in v1, so an http row with that audience shall fail evaluation.
8. A row shall not evaluate without an `audience`.

## Spoofed Host

9. A request from the public side shall get 302 when the public name is in `Host`, and 403 when the tailnet name is in `Host`, for every `tailnet` row.
10. No `tailnet` row shall return 2xx to the public side under any `Host`.

## Boundary

11. v1 shall admit only a guest that is routable from the edge host. A guest on frieren's `brlan` is not, and crossing to it belongs to EXP-118.
12. Two enabled rows shall not share a path, and a row shall not evaluate without a `guest` while enabled.

## Proof: the edge verify task

Edge verify is a planned task. It is not in the task graph yet, so this page names it in plain words.

13. Edge verify shall read the compiled registry and probe every enabled row from the public IP and from the tailnet.
14. Edge verify shall send the spoofed-Host request of statement 9 for every `tailnet` row.
15. With a row's guest stopped, edge verify shall report that row red and gatus shall show it red within one scrape interval.
16. Edge verify shall exit 0 only when every probe matches the row's `expect`. A row with no probe shall fail the run.
17. An exposure with no probe shall not be accepted as an exposure.

## Exit

18. stirling and the deck are rows.
19. A third tenant costs one row and one import.
20. `task checks:host HOST=delphi` and `task checks:tasks` exit 0, and the edge verify task exits 0.

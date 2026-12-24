# EXP-124 tasks

Each task names the command that proves it. Commands marked (nix host) cannot run in the sandbox that wrote this spec.

1. **Registry module and stirling row.** Done on this branch.
   Verify: `grep -c '^ *#' modules/services/fleet-exposure.nix` prints 0; the census ceiling in `flake/nix-comments.nix` is unchanged. (nix host) `task checks:host HOST=delphi` exits 0 and `nix eval --json .#nixosConfigurations.delphi.config.services.nginx.virtualHosts` is unchanged against main.
2. **Eval-time proof of the disabled row.** Compare the two vhosts' `locations` attribute names before and after.
   Verify: (nix host) `nix eval --json .#nixosConfigurations.delphi.config.services.nginx.virtualHosts --apply 'v: builtins.mapAttrs (_: x: builtins.attrNames x.locations) v'` gives the same list on main and on this branch.
3. **Enabled-row equivalence.** Evaluate delphi with `microvmGuest.stirling = 8082` and an address, on main and on the branch.
   Verify: (nix host) the stirling locations match except the documented `//` to `/` change.
4. **Wire cards and docs rows.** Feed `compiled.cards` to the service portal and `compiled.docsRows` to the generated docs.
   Verify: `nix build .#artifacts.docs`, then the row appears in the output; `task checks:host HOST=delphi`.
5. **Compile `transport = ssh`.** Socket unit, `Match` block and principals file from the row. Remove the assertion for `ssh`.
   Verify: (nix host) `task checks:host HOST=delphi`; `systemctl --diff` between generations lists only the deck's units.
6. **Edge verify task.** New `taskfiles/edge.yml`; until it lands, pages name it in plain words. Read `compiled.verify` through `nix eval --json`, probe each row from the public IP and from a tailnet client, send the spoofed Host.
   Verify: `task checks:tasks` passes; edge verify exits 0 on the live edge and exits non-zero with a row's guest stopped.
7. **Gatus check per row.** Emit one gatus endpoint per row from the registry.
   Verify: stop the guest, the row turns red within one scrape interval; edge verify reports the same row.
8. **Deck as a row.** Move the `slides` account, `Match`, principals file and the socket unit into one `transport = ssh` row.
   Verify: (nix host) `task checks:host HOST=delphi`; edge verify green; `ssh slides@<public name>` still reaches the deck.
9. **Delete test.** Disable the stirling row and the deck row.
   Verify: `systemctl --diff` between generations shows only their artifacts; edge verify no longer lists them.
10. **Third tenant.** Add one row and one import for a co-located guest.
   Verify: edge verify green with no other file touched.

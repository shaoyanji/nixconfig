# The remaining HM chains: roles.home's minimal hardcode and the user.base/user.ai leaf lists

Archived from the `AGENTS.nix` note `hm-leaf-chain-split` (kind proposal, status DELIVERED, dated 2026-11-24), moved here on 2026-11-28 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

Blast radius (ops:kg:blast + host-inventory join — the kg sees static
self.modules."x" references but not the dynamic hmModules resolution, so
roles.lean/roles.demo show 0 importers while clanker/demo consume them):

- roles.home → 12 embedded hosts via the fleet.hmUserModules default:
  poseidon, eisen, frieren, stark, fern, schneeeule, scratch, aristotle,
  diogenes, aceofspades, ancientace, cassini.
- roles.minimal → those 12 via roles/home's hardcoded import, plus
  hmModules on mtfuji, kellerbench, deckstation, delphi, applevalley,
  ares, guckloch, sledgehammer (containers), alarm, kali — 22 hosts.
- user.base (scripts, lf, env, shell, sops, helix, lynx) and user.ai
  (aichat, antigravity-cli, skills, freebuff-remote, mainframe-remotes,
  zed-mcp) → the same 22 through minimal. Containers pay the import
  surface then gate it off (noDE: profiles.ai.enable=false).
- roles.lean (clanker) and roles.demo (demo): already per-host.

Plan, consistent with list-per-host / map-shared:
1. `minimal` becomes a named entry in roles/home's features map; every
   embedded host's hmFeatures gains it (drv-identical) so the base+ai
   floor is droppable per host.
2. roles.minimal's list becomes the same map shape (hmMinimalFeatures),
   or dissolves into the 10 consumers' hmModules (penguin's pattern).
3. user.base / user.ai lists become per-host data (hmBaseFeatures /
   hmAiFeatures) so a container's AI-off is data, not option disables.

Landed: minimal is a named feature; user.base/user.ai take
hmBaseFeatures/hmAiFeatures args via extraSpecialArgs in all four
chains. Containers then dropped user.ai entirely — hmModules names
user.base + shell + user.ai.skills, and noDE's profiles.ai enable
went with the surface it gated. 30/30 drv-identical both times.

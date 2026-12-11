#!/usr/bin/env bash
# dns-failover-check.sh — verify a declared DNS resolver group actually answers,
# and whether it can fail over at all.
#
# Why: frieren is the fleet's only resolver (HC-3). `profiles.dnsFailover`
# *declares* the group, but a declaration is not a working failover path. This
# reads the group from that same declaration (so it cannot drift from the
# config) and proves the two things the exit criteria name:
#   * every resolver in the group answers the wildcard zone with the declared
#     address — "dig against the secondary returns the wildcard record";
#   * the group has more than one member, i.e. there is somewhere to fail over
#     TO. A one-member "group" is a single point of failure, not HA, so this is
#     reported as *not evaluable* rather than as a pass.
# When a `virtualIp` is declared it also proves the VIP has one owner: a duplicate
# configured twice on this host is read from `ip`, two reply MACs from `arping`.
#
# Two deliberate choices, both learned from the live host:
#   * Probe a SUBDOMAIN (`NAME`, default `hc3-check.<zone>`), not the apex.
#     The apex can carry a local override — on frieren `frieren.lan` answers
#     127.0.0.1 (TTL 0) while `photos.frieren.lan` answers 192.168.3.25 — and a
#     wildcard's job is subdomains. Set NAME=<zone> to test the apex anyway.
#   * Query a resolver that IS this host through 127.0.0.1, and say so. A packet
#     to the host's own LAN address arrives on `lo`, where dnsmasq's
#     `interface=<lan>` scoping drops it (@192.168.3.25 times out while
#     @127.0.0.1 answers), so the LAN path cannot be exercised from the host
#     itself. The pass is annotated so it is not read as "the LAN path works".
#
# Redundancy has two shapes, and counting entries in `resolvers` only sees one:
#   * client-side — clients are handed the member addresses, so >= 2 entries is
#     the proof that there is somewhere to fall back to;
#   * VRRP — clients are handed ONE address that floats between nodes, so a
#     single entry is correct by design and the group is proven by that address
#     answering the zone while exactly one MAC owns it (two owners = two
#     MASTERs, i.e. split brain).
#
# Exit codes: 0 = group healthy AND redundant; 1 = a listed resolver failed to
#   answer the zone, the VIP answered from two MACs (split brain), or a client's
#   declared resolvers cannot fall over; 2 = the failover path cannot be
#   evaluated (no dig/jq/nix, nix eval failed, one member and no probed VIP).
#
# A group that answers is still not a failover a client performs. The client
# half reads profiles.dnsClient from CLIENT and proves it the only way that
# counts: libc's own DNS resolver, in a private mount namespace, is handed a
# blackholed server first and the client's last declared entry second, and must
# still resolve. A blackhole-only control runs first, so a pass cannot be an
# empty test. The same loop names the silent failure a household actually gets:
# an entry that answers public names but not the zone (the router's 9.9.9.9),
# which looks like a fallback until every *.lan name NXDOMAINs.
#
# A silent member is classified before it is failed, because the three causes need
# three different people: `DOWN` = no route (the host is not on the LAN — walk to the
# board), `FAIL` = reached but refused or timed out (a resolver that is down), and
# `FAIL` with a wrong answer = a zone or record fault. One message used to cover all
# three, so an absent board read as a bad answer and sat unexplained for days.
#
# The kernel's transport verdict is quoted, never paraphrased into a claim it cannot
# support. EHOSTUNREACH ("host unreachable") is an ARP failure and does prove absence
# on-link; a plain timeout proves nothing — an absent host and one with :53 dropped
# read identically — so it prints `SILENT` and says which two causes share the bucket.
# A neighbour-table probe was tried and dropped: it is empty after a failed ARP, so it
# reported `unknown` for both an absent board and a reachable off-link resolver.
#
# The VIP probe has the same rule, learned on the live host (2026-11-29): keepalived
# held `192.168.3.50/32` on enp1s0 while the Wi-Fi profile (`ipv4.method=auto`) carried
# a *leased* `.50/24` on wlp2s0, so this host answered ARP for its own VIP twice — a
# duplicate address, which is the state the design exists to prevent. `arping` cannot
# see that, and cannot probe a locally held VIP at all (it sources the request from
# the VIP, so it never receives a reply); it also needs CAP_NET_RAW, which an ordinary
# agent shell does not have. So a duplicate is proved from `ip` first, and an
# unprivileged or self-probe prints its real cause instead of "is the group up?".
# Fixture: `bash tests/dns-failover/run.sh` replays the two-owner state this
# gate was built from and the single-owner state that must pass, with `nix` and
# `dig` stubbed and the address table passed in (IP_ADDRS), so neither needs the
# live network.
set -uo pipefail

HOST="${HOST:-frieren}"
NAME_OVERRIDE="${NAME:-}"
EXPECT_OVERRIDE="${EXPECT:-}"
RESOLVERS_OVERRIDE="${RESOLVERS:-}"
VIP_OVERRIDE="${VIP-}"
IFACE="${IFACE:-}"
# Fixture seams (tests/dns-failover/run.sh): read the address table from a file
# instead of `ip`, and skip the client half. Neither is set on a live run.
IP_ADDRS="${IP_ADDRS:-}"
SKIP_CLIENT="${SKIP_CLIENT:-0}"

ip_addrs() {
  if [ -n "$IP_ADDRS" ]; then cat "$IP_ADDRS"; else ip -o -4 addr show 2>/dev/null; fi
}

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$repo_root" || exit 2

for bin in nix jq dig; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "ERROR: $bin is required" >&2
    exit 2
  }
done

# --- the declaration (authoritative: the merged option, not a grep) -----------
cfg_json="$(
  nix eval --json --extra-experimental-features 'nix-command flakes pipe-operators' \
    ".?submodules=1#nixosConfigurations.${HOST}.config.profiles.dnsFailover" 2>/dev/null
)" || {
  echo "ERROR: nix eval failed for ${HOST}.config.profiles.dnsFailover" >&2
  echo "       (is HOST a host that enables profiles.dnsFailover?)" >&2
  exit 2
}

zone="$(jq -r '.zone' <<<"$cfg_json")"
probe="${NAME_OVERRIDE:-hc3-check.${zone}}"
expect="${EXPECT_OVERRIDE:-$(jq -r '.zoneAddress' <<<"$cfg_json")}"
vip="${VIP_OVERRIDE:-$(jq -r '.virtualIp // empty' <<<"$cfg_json")}"

if [ -n "$RESOLVERS_OVERRIDE" ]; then
  group="$(tr ' ,' '\n\n' <<<"$RESOLVERS_OVERRIDE")"
else
  group="$(jq -r '.resolvers[]?' <<<"$cfg_json")"
fi

mapfile -t resolvers < <(printf '%s\n' "$group" | grep -E '^[0-9A-Fa-f:.]+$' || true)

# Addresses this host owns — used to route self-queries through loopback.
local_addrs="$(ip_addrs | awk '{print $4}' | cut -d/ -f1)"
is_local() { printf '%s\n' "$local_addrs" | grep -qxF "$1"; }

echo "=== dns failover check: ${HOST} (zone ${zone}, probe ${probe} -> ${expect}) ==="
printf 'resolvers: %s\n' "${resolvers[*]:-<none declared>}"
echo

if [ "${#resolvers[@]}" -eq 0 ]; then
  echo "ERROR: no resolvers declared in profiles.dnsFailover.resolvers" >&2
  exit 2
fi

# --- every member must answer the wildcard zone ------------------------------
failed=""
unreachable=""
silent=""
for r in "${resolvers[@]}"; do
  if is_local "$r"; then
    query=127.0.0.1
    note=" (local resolver; queried via loopback, LAN path not exercised)"
  else
    query="$r"
    note=""
  fi
  # Both streams: `dig +short` prints its transport errors to stderr, and a
  # transport error is what sends the member to the presence probe below.
  raw="$(dig +short +time=2 +tries=1 "@${query}" "${probe}" A 2>&1)"
  digrc=$?
  answer="$(printf '%s\n' "$raw" | grep -E '^[0-9A-Fa-f:.]+$' | head -n1)"
  if [ "$answer" = "$expect" ]; then
    echo "OK    ${r} answers ${probe} -> ${answer}${note}"
    continue
  fi
  if [ -n "$answer" ]; then
    echo "FAIL  ${r} answered '${answer}' for ${probe} (expected ${expect})${note}"
    failed="${failed}${r} "
    continue
  fi
  # dig exits 0 for a reply that carries no A record (NXDOMAIN, NOERROR/empty): the
  # resolver answered and the zone is wrong. Only a non-zero exit is a transport
  # problem, which is the case the presence question belongs to.
  if [ "$digrc" -eq 0 ]; then
    echo "FAIL  ${r} answered ${probe} with no A record (expected ${expect}) — zone or record fault${note}"
    failed="${failed}${r} "
    continue
  fi
  case "$raw" in
    *"connection refused"*)
      # A refusal is a reply from the host: presence is proven, the resolver is not up.
      echo "FAIL  ${r} refuses DNS on :53 — host up, resolver not listening${note}"
      failed="${failed}${r} "
      ;;
    *"host unreachable"* | *"network is unreachable"* | *"No route to host"*)
      echo "DOWN  ${r} is unreachable — the kernel's ARP for it failed: no host on the LAN${note}"
      unreachable="${unreachable}${r} "
      ;;
    *)
      echo "SILENT ${r} gave no DNS answer and no reachability verdict${note} (dig: $(printf '%s' "$raw" | tr '\n' ' ' | cut -c1-60)) — an absent host and a filtered :53 read the same here, so check the board before the zone"
      silent="${silent}${r} "
      ;;
  esac
done
echo

# --- client-side failover: the property the group exists to provide -----------
CLIENTS="${CLIENTS:-${CLIENT:-frieren delphi}}"
# RFC 5737 TEST-NET-1: a server that can never answer, so the first entry the
# client is handed is dead by construction and no live service is touched.
BLACKHOLE="${BLACKHOLE:-192.0.2.1}"
client_fail=""
client_note=""

is_loopback() {
  case "$1" in
    127.* | ::1) return 0 ;;
    *) return 1 ;;
  esac
}

inventory_json="$(nix eval --json --extra-experimental-features 'nix-command flakes pipe-operators' '.#inventory.hosts' 2>/dev/null || printf '{}')"

if [ "$SKIP_CLIENT" = "1" ]; then
  echo "NOTE  client half skipped (SKIP_CLIENT=1)"
else
  for client in $CLIENTS; do
    client_resolvers=()
    if client_json="$(nix eval --json --extra-experimental-features 'nix-command flakes pipe-operators' \
        ".?submodules=1#nixosConfigurations.${client}.config.networking.nameservers" 2>/dev/null)"; then
      mapfile -t client_resolvers < <(jq -r '.[]?' <<<"$client_json")
    else
      client_note="${client_note:+${client_note}; }${client} did not evaluate"
      echo "WARN  client ${client} did not evaluate"
      continue
    fi

    echo "client ${client}: ${client_resolvers[*]:-<none declared>}"
    if [ "${#client_resolvers[@]}" -eq 0 ]; then
      echo "FAIL  client ${client} declares no resolvers"
      client_fail="${client_fail}${client}:none "
      continue
    fi

    client_zone_ok=0
    client_independent=""
    client_tailnet_ip="$(jq -r --arg client "$client" '.[$client].network.tailscale_ip // empty' <<<"$inventory_json")"
    for r in "${client_resolvers[@]}"; do
      if ! is_loopback "$r" && [ "$r" != "$client_tailnet_ip" ]; then
        client_independent="${client_independent}${r} "
      fi
      query="$r"
      probe_as=""
      if is_loopback "$r"; then
        if [ "$client" = "$(hostname)" ]; then
          query=127.0.0.1
        elif [ -n "$client_tailnet_ip" ]; then
          query="$client_tailnet_ip"
          probe_as=" (loopback on ${client}, probed as ${query})"
        fi
      elif is_local "$r"; then
        query=127.0.0.1
      fi
      pub="$(dig +short +time=2 +tries=1 -4 "@${query}" one.one.one.one A 2>/dev/null | grep -E '^[0-9.]+$' | head -n1)"
      zone_answer="$(dig +short +time=2 +tries=1 -4 "@${query}" "${probe}" A 2>/dev/null | grep -E '^[0-9.]+$' | head -n1)"
      if [ "$zone_answer" = "$expect" ]; then client_zone_ok=$((client_zone_ok + 1)); fi
      if [ -z "$pub" ]; then
        echo "FAIL  ${client} entry ${r} answers no public name — a resolver the client cannot use${probe_as}"
        client_fail="${client_fail}${client}:${r}:public "
      elif [ "$zone_answer" = "$expect" ]; then
        echo "OK    ${client} entry ${r} answers public names and the zone${probe_as}"
      else
        echo "NOTE  ${client} entry ${r} answers public names but not ${probe} — a fallback that silently drops every .lan name${probe_as}"
      fi
    done

    if [ "${#client_resolvers[@]}" -lt 2 ]; then
      echo "FAIL  client ${client} declares one resolver — one address to lose is a single point, not failover"
      client_fail="${client_fail}${client}:single "
    fi
    if [ -z "$client_independent" ]; then
      echo "FAIL  client ${client} has no independent resolver entry — loopback and its own node address are the same service it can lose"
      client_fail="${client_fail}${client}:no-independent "
    fi
    if [ "$client_zone_ok" -eq 0 ]; then
      echo "FAIL  no entry ${client} declares answers the zone — a client that falls over loses every .lan name"
      client_fail="${client_fail}${client}:no-zone "
    fi

    if [ "${#client_resolvers[@]}" -ge 2 ] && [ -n "$client_independent" ]; then
      if command -v unshare >/dev/null 2>&1 && command -v getent >/dev/null 2>&1; then
        nss="$(mktemp)"
        rc_dead="$(mktemp)"
        rc_pair="$(mktemp)"
        printf 'hosts: files dns\n' >"$nss"
        printf 'nameserver %s\noptions timeout:1 attempts:1\n' "$BLACKHOLE" >"$rc_dead"
        printf 'nameserver %s\n' "$BLACKHOLE" >"$rc_pair"
        for r in "${client_resolvers[@]:1}"; do
          printf 'nameserver %s\n' "$r" >>"$rc_pair"
        done
        printf 'options timeout:1 attempts:1\n' >>"$rc_pair"
        if ! timeout 15 unshare -rm bash -c "mount --bind '$nss' /etc/nsswitch.conf && mount --bind '$rc_dead' /etc/resolv.conf && echo ns-ok" 2>/dev/null | grep -q ns-ok; then
          client_note="${client_note:+${client_note}; }cannot mount a private resolv.conf here, client failover unproven"
        elif timeout 15 unshare -rm bash -c "mount --bind '$nss' /etc/nsswitch.conf && mount --bind '$rc_dead' /etc/resolv.conf && getent -s dns hosts one.one.one.one" >/dev/null 2>&1; then
          echo "FAIL  the blackhole control answered — the failover proof would be empty"
          client_fail="${client_fail}control "
        elif answer="$(timeout 15 unshare -rm bash -c "mount --bind '$nss' /etc/nsswitch.conf && mount --bind '$rc_pair' /etc/resolv.conf && getent -s dns hosts one.one.one.one" 2>/dev/null)" && [ -n "$answer" ]; then
          echo "OK    client ${client} handed ${BLACKHOLE} first still resolves through its declared fallback chain"
        else
          echo "FAIL  client ${client} did not fall over from ${BLACKHOLE} through its declared fallback chain"
          client_fail="${client_fail}${client}:nofallback "
        fi
        rm -f "$nss" "$rc_dead" "$rc_pair"
      else
        client_note="${client_note:+${client_note}; }unshare or getent unavailable, client failover unproven"
      fi
    fi
  done
fi
echo

# --- split brain on the VRRP VIP (only when one is declared) -----------------
vip_split=""
vip_checked="no"
# `yes` only when the address answered and one MAC owned it — the positive
# evidence the redundancy rule below needs. Reachability alone is not it: an
# address nobody answers is a group that is down, not a group that can fail over.
vip_owned="no"
if [ -n "$vip" ]; then
  # A duplicate on this host is provable without privileges: `ip` lists every place
  # the address is configured, and two interfaces is two owners whatever keepalived
  # elects. This runs before any ARP probe because the probe cannot see it.
  vip_ifaces="$(ip_addrs | awk -v v="$vip" '{split($4, a, "/"); if (a[1] == v) print $2 ":" $4}')"
  vip_iface_count="$(printf '%s\n' "$vip_ifaces" | grep -c . || true)"
  if [ "$vip_iface_count" -gt 1 ]; then
    echo "FAIL  VIP ${vip} is configured ${vip_iface_count} times on this host — a second copy is a duplicate address, not failover:"
    printf '        %s\n' $vip_ifaces
    echo "        Each copy answers ARP for ${vip}, so the peer can never take the traffic cleanly."
    echo "        A leased or static address on the VIP is the owner to remove, not keepalived."
    vip_split="yes"
    vip_checked="yes"
  elif [ "$vip_iface_count" -eq 1 ]; then
    # One copy is the healthy MASTER state, and the share of the rule this host can
    # prove: a duplicate is the failure. ARP queries source from the VIP itself, so
    # the LAN-side owner still wants a probe from another host.
    echo "OK    VIP ${vip} is configured once on this host (${vip_ifaces}) — no duplicate; ARP ownership needs another LAN host"
    vip_checked="local"
    vip_owned="yes"
  elif command -v arping >/dev/null 2>&1; then
    iface_args=()
    [ -n "$IFACE" ] && iface_args=(-I "$IFACE")
    arp_raw="$(arping -c 4 -w 3 "${iface_args[@]}" "$vip" 2>&1)"
    arp_rc=$?
    case "$arp_raw" in
      *"Operation not permitted"* | *"socket: "*)
        echo "WARN  arping cannot open a raw socket (needs CAP_NET_RAW) — the VIP's owner is unproven from here, which is not the same as absent"
        vip_checked="unprivileged"
        ;;
      *)
        macs="$(printf '%s\n' "$arp_raw" | grep -oE '\[[0-9A-Fa-f:]{17}\]' | tr -d '[]' | sort -u || true)"
        mac_count="$(printf '%s\n' "$macs" | grep -c . || true)"
        vip_checked="yes"
        if [ "$mac_count" -gt 1 ]; then
          vip_split="yes"
          echo "FAIL  VIP ${vip} answered from ${mac_count} MACs — split brain:"
          printf '        %s\n' $macs
        elif [ "$mac_count" -eq 1 ]; then
          vip_owned="yes"
          echo "OK    VIP ${vip} owned by exactly one MAC (${macs})"
        else
          echo "WARN  arping got no reply (rc ${arp_rc}) — no ARP owner seen; an absent group and a filtered L2 read the same here"
        fi
        ;;
    esac
  else
    echo "WARN  arping not available; skipped the VIP split-brain probe"
    vip_checked="no-arping"
  fi
fi

# --- a duplicate VIP is a failure, never "not evaluable" ---------------------
if [ "$vip_split" = "yes" ]; then
  echo "ERROR: VIP ${vip} has more than one owner — a duplicate address, not a failover group." >&2
  exit 1
fi

# --- redundancy: a group of one is not failover ------------------------------
echo
if [ "${#resolvers[@]}" -lt 2 ] && [ "$vip_owned" != "yes" ]; then
  echo "NOT EVALUABLE: ${#resolvers[@]} resolver(s) declared and no probed VIP — a"
  echo "               one-member group proves the primary answers, not that failover"
  echo "               works. Provision a second always-on resolver and either list both"
  echo "               addresses in profiles.dnsFailover.resolvers or declare a"
  echo "               virtualIp both nodes hold."
  echo "               A VIP left undecided (held here, no arping, or unprivileged)"
  echo "               stays undecided on purpose: RESOLVERS=\"<primary> <secondary>\""
  echo "               checks the members directly."
  exit 2
fi

if [ "${#resolvers[@]}" -lt 2 ]; then
  echo "Redundancy: VRRP VIP ${vip} (one client address, floating between the group's"
  echo "            nodes). Priority decides MASTER; the peer itself is not enumerable"
  echo "            from one host's config — probe it after a switch with"
  echo "            RESOLVERS=\"<primary> <secondary>\"."
fi

if [ -n "$client_fail" ]; then
  echo "ERROR: client failover: ${client_fail}" >&2
  exit 1
fi
if [ -n "$client_note" ]; then
  echo "ERROR: client failover unproven: ${client_note}" >&2
  exit 2
fi
if [ -n "$failed" ]; then
  echo "ERROR: resolvers did not answer the zone: ${failed}" >&2
  [ -n "$unreachable" ] && echo "       unreachable as well (absent from the LAN, not a zone fault): ${unreachable}" >&2
  exit 1
fi
if [ -n "$unreachable" ]; then
  echo "ERROR: no route to ${unreachable}— a host that is not on the LAN cannot answer the zone." >&2
  echo "       Bring the board up (or drop it from the group) before reading this as a" >&2
  echo "       resolver fault." >&2
  [ -n "$silent" ] && echo "       also silent with no verdict: ${silent}" >&2
  exit 1
fi
if [ -n "$silent" ]; then
  echo "ERROR: no DNS answer from ${silent}and no verdict on whether the host is up." >&2
  echo "       An absent host and a resolver whose :53 is filtered are indistinguishable" >&2
  echo "       from here: check the board is powered and on the LAN first." >&2
  exit 1
fi

echo "OK: group answers the zone and is redundant (\
${#resolvers[@]} resolver(s) declared, VIP checked: ${vip_checked}, VIP owned: ${vip_owned})"
exit 0

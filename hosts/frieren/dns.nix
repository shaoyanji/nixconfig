# frieren's resolver role: modules/net/dns plus the tailnet failover peer for the
# shared 10.99.0.53, so losing either node does not lose tailnet DNS.
# Failover design: docs/dns-failover.md; the second-resolver open item: note dns-second-resolver.
{
  self,
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    self.modules."net.dns"
  ];

  # --- tailnet failover peer for 10.99.0.53 ---------------------------------
  # delphi was built as the second member of this group; without frieren advertising the same /32
  # the address is served by delphi alone, so losing delphi loses tailnet DNS. Both nodes bind
  # 10.99.0.53 on lo (the shared module) and advertise it; Tailscale treats the two advertisements
  # as a failover set and moves the route to the survivor (~15 s). pihole-ftl already listens on
  # 0.0.0.0:53, so nothing else has to change for it to answer on the bound address. The module
  # advertises the /32; only the LAN route is declared here.
  # Home: docs/dns-failover.md §"Current state" and §"The tailnet layer".
  profiles.tailnetDnsAddress = {
    enable = true;
    advertiseRoutes = ["192.168.3.0/24"];
  };

  # --- primary resolver role (HC-3) -----------------------------------------
  # The reusable resolver core — unbound + pihole-ftl's filtering config + the wildcard zone + the
  # LAN firewall hole — lives in modules/net/dns/failover.nix. frieren is the fleet PRIMARY; host
  # policy (extra address= records, the tailscale interface line, PXE proxyDHCP, blocklists, the web
  # UI) stays here and is fed in. Failover is VRRP: minyx (hosts/minyx/dns.nix) is the second member,
  # MASTER here at 150 and BACKUP there at 100, so it can only take the address when this resolver
  # stops answering the zone — the probe's -60 drops this node to 90, under minyx's 100. Both halves must deploy together — the 2026-10-27 outage was one half
  # live on an address nobody had reserved. `192.168.3.50` is not this host's `.25` and not minyx's
  # `.9`: a VIP duplicating an address already on the wire is a duplicate, not redundancy, and a
  # lease naming it is an owner too — `.98` is the Wi-Fi identity, so `.50` must never appear there.
  # Unicast peers; `checks:dns:failover` and docs/dns-failover.md (§Choosing the VIP).
  profiles.dnsFailover = {
    enable = true;
    role = "primary";
    lanInterface = "enp1s0";
    zone = "frieren.lan";
    zoneAddress = "192.168.3.25";
    # The VIP is the only resolver clients are configured with; `.25` stays what
    # every *.frieren.lan record points at.
    resolvers = ["192.168.3.50"];
    hostFallbackResolvers = [config.fleet.inventory.hosts.delphi.network.tailscale_ip];
    virtualIp = "192.168.3.50";
    virtualRouterId = 50;
    unicastPeers = ["192.168.3.3"];
    primaryPriority = 150;
    extraDnsmasqLines =
      [
        "interface=tailscale0"
        "interface=wlp2s0"
        "interface=enp0s20f0u2u1i5"
        # eisen's local LLM API (llama.cpp OpenAI /v1) resolves to its stable
        # tailnet address; LAN clients reach it over the tailnet.
        "address=/eisen.lan/100.119.172.99"
        # Laya decision model (Jev-compatible /v1/systemone) on eisen; same
        # tailnet address, exposed as its own nginx vhost on :80.
        "address=/laya.lan/100.119.172.99"
        # Qwen3-TTS speech server on eisen (OpenAI-compatible /v1/audio/speech);
        # nginx vhost on :80, tailscale serve :8444.
        "address=/tts.lan/100.119.172.99"
        # The gokrazy appliance has no LAN A record: its name lives in the
        # tailnet. A conditional forward asks MagicDNS (served by the local
        # tailscaled) instead of pinning an address, so `gok update` resolves the
        # instance Hostname and the answer follows the node wherever it moves.
        "server=/gok/100.100.100.100"
        # Whole tailnet zone: every `*.cloudforest-kardashev.ts.net` name is
        # answered by MagicDNS, which follows the node. Without this the fleet
        # resolver returns NXDOMAIN for tailnet FQDNs, so any browser on the LAN
        # gets "Server Not Found" for frieren.<tailnet>.ts.net (measured
        # 2026-10-26: MagicDNS answered, pihole did not).
        "server=/cloudforest-kardashev.ts.net/100.100.100.100"
        # --- Steam content cache (services.steamCache) -----------------------
        # `content`, the allowlist, ON since 2026-11-09. The names derive from
        # `dnsSteer` in `steamCache.dnsmasqLines` — this file only splices them
        # in, so the resolver policy has one home.
        # Home: docs/steam-cache.md §"Steering, and the shape that broke matchmaking".
      ]
      ++ config.services.steamCache.dnsmasqLines
      ++ [
        # --- PXE proxyDHCP for iVentoy (ExternalNet mode on :16000/:69) ---
        # Answer ONLY PXE clients on the LAN; never lease IPs — the Huawei router
        # (192.168.3.1) remains the sole DHCP server. dnsmasq proxy mode
        # waits 2s for the real DHCP server's OFFER and only supplies the
        # PXE boot options the router lacks.
        "dhcp-range=192.168.3.25,proxy,255.255.255.0"
        # /var/lib/misc is read-only on NixOS — without a writable lease file
        # dnsmasq's DHCP subsystem aborts and UDP 67 never binds.
        "dhcp-leasefile=/var/lib/pihole/dnsmasq.leases"
        # Arch-specific boot file -> iVentoy's virtual loader names. The
        # suffix (16000) must match iVentoy's HTTP PXE port.
        "pxe-service=x86PC,\"Boot from network (BIOS)\",iventoy_loader_16000_bios,192.168.3.25"
        "pxe-service=X86-64_EFI,\"Boot from network (UEFI)\",iventoy_loader_16000_uefi,192.168.3.25"
      ];
  };

  # Tailnet DNS should stay manually managed after deployment:
  # sudo tailscale up --accept-dns=false
  services.tailscale.enable = true;

  # Ensure tailscaled starts on boot with network ready
  systemd.services.tailscaled = {
    after = ["network-online.target"];
    wants = ["network-online.target"];
  };

  # Subnet router plus SNAT for the LAN portal, and no accepted DNS so the
  # resolver never queries through the address it serves. Why:
  # .agents/deploy/hosts/frieren.md §"Resolver networking".
  fleet.tailscale = {
    clientPolicy = true;
    acceptDns = false;
    acceptRoutes = false;
  };
  services.tailscale.extraSetFlags = [
    "--ssh=true"
  ];
  # The advertised routes (`192.168.3.0/24` + the DNS /32) are composed by
  # net/dns/tailnet-address.nix from `advertiseRoutes`, so they cannot
  # drift from the address this host actually binds.

  # The resolved stub listener is off so pihole-ftl owns :53, and LLMNR is off
  # because nothing on the LAN uses UDP 5355. Why:
  # .agents/deploy/hosts/frieren.md §"Resolver networking".
  services.resolved.settings.Resolve = {
    DNSStubListener = "no";
    LLMNR = false;
    Domains = ["~frieren.lan"];
  };

  # Point the host resolver at FTL instead of the router: glibc -> FTL (127.0.0.1:53) -> unbound
  # (127.0.0.1#5335), with the VIP written beside it as the second server and a one-second wait,
  # so FTL dying costs one query rather than a ten-second stall. NetworkManager used to inject the
  # router (192.168.3.1) from DHCP as resolved's per-link upstream, which leaked into
  # /etc/resolv.conf; dns="none" stops NM managing DNS. mkForce: nixpkgs defaults "systemd-resolved".
  networking.networkmanager.dns = lib.mkForce "none";

  # pihole-ftl references tailscale0 interface, must wait for tailscaled.
  # Restart=always: the resolver is the one unit whose death every client feels,
  # so a crash recovers itself instead of waiting for a human to notice.
  systemd.services.pihole-ftl = {
    after = ["tailscaled.service"];
    unitConfig = {
      X-Fleet-Role = "daemon";
      StartLimitIntervalSec = 0;
    };
    serviceConfig.Restart = lib.mkDefault "always";
    # Measured 2026-10-28: 13 threads × glibc's 64 MiB per-arena heap = 2.1 GB of address space in
    # 12 heaps, 934 MB of it swapped out, for a resolver whose live set is ~840 MB (2.6 M queries FTL
    # imports at startup — `database.DBimport = false` and `maxDBdays = 1` are both ignored by 6.7.1,
    # tested via bind-mounted config). Two arenas put the peak at 1.10 GB and swap at zero;
    # MemoryHigh is the guard against a future FTL outgrowing it.
    environment.MALLOC_ARENA_MAX = "2";
    serviceConfig.MemoryHigh = "1200M";
  };

  # Assertions, not memory: the tailnet zone must be forwarded or every *.ts.net
  # URL is NXDOMAIN. Why: .agents/deploy/hosts/frieren.md §"Resolver guards".
  assertions = [
    {
      assertion =
        builtins.any (
          l: builtins.match "server=.*cloudforest-kardashev\\.ts\\.net.*" l != null
        )
        config.profiles.dnsFailover.extraDnsmasqLines;
      message = "dns: extraDnsmasqLines must forward the tailnet zone to MagicDNS (server=/cloudforest-kardashev.ts.net/100.100.100.100), or tailnet FQDNs resolve nowhere on the LAN.";
    }
  ];

  systemd.services.pihole-ftl-setup = {
    after = [
      "tailscaled.service"
      "pihole-ftl.service"
    ];
    wants = ["pihole-ftl.service"];
    # `after=` orders start-up, not a socket; upstream's 1.5 s retry outlasts the boot import here. docs/dns-failover.md
    serviceConfig.ExecStartPre = pkgs.writeShellScript "wait-for-ftl-api" ''
      ui="${lib.head (lib.splitString "," config.services.pihole-web.ports)}"
      for _ in {1..120}; do
        ${pkgs.curl}/bin/curl -sf -o /dev/null "http://$ui/api/info/login" && exit 0
        sleep 2
      done
      echo "FTL API did not answer within 240 s" >&2
      exit 1
    '';
  };

  # Upstream's deleter is replaced: its calendar-day cutoff measured 8.77 days,
  # `ConditionFileNotEmpty` in [Service] never ran, and SQLite keeps its
  # high-water mark. Why: .agents/deploy/hosts/frieren.md §"Pi-hole log retention".
  systemd.services.pihole-ftl-log-deleter = {
    serviceConfig.ExecStart = lib.mkForce (
      pkgs.writeShellScript "pihole-ftl-log-delete" ''
        set -u
        db='${config.services.pihole-ftl.settings.files.database}'
        sql='${lib.getExe config.services.pihole-ftl.package}'
        [ -s "$db" ] || { echo "$db absent or empty — nothing to delete"; exit 0; }

        echo "Deleting query logs older than 7 days (rolling window)"
        "$sql" sqlite3 "$db" \
          "PRAGMA busy_timeout=60000; DELETE FROM query_storage WHERE timestamp <= CAST(strftime('%s','now') AS INT) - 604800; SELECT changes() FROM query_storage LIMIT 1;"

        free=$("$sql" sqlite3 "$db" "PRAGMA freelist_count;")
        if [ "''${free:-0}" -gt 4096 ]; then
          echo "reclaiming $free free pages ($(( free * 4096 / 1024 / 1024 )) MiB) with VACUUM"
          "$sql" sqlite3 "$db" "PRAGMA busy_timeout=60000; VACUUM;" || echo "VACUUM deferred (database busy)"
        else
          echo "''${free:-0} free pages — nothing to reclaim"
        fi
      ''
    );
  };

  # Host policy on top of the profile's resolver core: what to block and how
  # long to keep logs. The `settings` block (dns/database/dnsmasq_lines) is
  # owned by profiles.dnsFailover and must not be redefined here.
  services.pihole-ftl = {
    # Log containment: keep FTL.log lean and auto-purge old DB queries
    queryLogDeleter = {
      enable = true;
      # `age` only feeds the message string: the ExecStart above owns the window.
      age = 7;
      # Hourly, so a rolling 7-day cutoff is honoured within the hour. The run
      # itself is one indexed DELETE plus a freelist_count read, and does nothing
      # at all when there is nothing old to remove.
      interval = "hourly";
    };
    lists = [
      {
        url = "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-gambling-porn/hosts";
        description = "StevenBlack fake news, gambling, and porn blocklist";
      }
      {
        url = "https://s3.amazonaws.com/lists.disconnect.me/simple_tracking.txt";
        description = "Disconnect tracking blocklist";
      }
    ];
  };

  # Pi-hole admin UI. The bind stays loopback (HC-7); the LAN reaches it through the
  # `pihole.frieren.lan` vhost in reverse-proxy.nix, which is also the portal card. FTL's
  # `webserver.port` accepts an interface prefix — how the bind is narrowed without a second
  # listener. The UI cannot be turned off while `lists` is non-empty: nixpkgs loads those blocklists
  # through the web API and asserts on `webserver.port = ""` plus lists.
  services.pihole-web = {
    enable = true;
    ports = ["127.0.0.1:8080"];
  };

  # No per-interface lists here: 53 (DNS), 67/4011 (PXE proxyDHCP) and the rest
  # are rows in `hosts/frieren/firewall-scope.nix`, which opens them on every
  # scoped interface. `profiles.dnsFailover` opens 53 on the LAN NIC itself; the
  # registry's row makes that a subset rather than the only path.
}

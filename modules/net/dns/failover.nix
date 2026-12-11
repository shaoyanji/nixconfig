# DNS high availability: one reusable, role-based resolver stack (HC-3). Two
# backends, one declaration — `pihole` (frieren) or `blocky` (minyx, 1 GiB).
# Address rules, preconditions and the takeover test: docs/dns-failover.md.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.profiles.dnsFailover;

  isPrimary = cfg.role == "primary";

  # One gate for the whole VRRP half: emitting an instance with a null router id
  # would hit the option's type checker before the split-brain assertion could
  # explain itself, and an open VRRP hole without an instance is a hole.
  vrrpOn = cfg.virtualIp != null && cfg.virtualRouterId != null;

  usePihole = cfg.backend == "pihole";
  useBlocky = cfg.backend == "blocky";

  # Demote the node whose *resolver* died, on a wildcard name: frieren answers
  # its own apex with 127.0.0.1. Why an empty answer fails: docs/dns-failover.md.
  dnsProbe = pkgs.writeShellScript "dns-vrrp-probe" ''
    set -eu
    answer="$(${pkgs.dnsutils}/bin/dig +short +time=2 +tries=1 -4 @127.0.0.1 "dns-probe.${cfg.zone}" A)"
    [ "$answer" = "${cfg.zoneAddress}" ]
  '';

  vrrpPriority =
    if isPrimary
    then cfg.primaryPriority
    else cfg.secondaryPriority;

  # What the DNS track script takes off a failing node's priority. The
  # assertion below proves the subtraction actually crosses the peer.
  demoteWeight = 60;

  hostServers = lib.unique <| ["127.0.0.1"] ++ cfg.resolvers ++ lib.optional (cfg.virtualIp != null) cfg.virtualIp ++ cfg.hostFallbackResolvers;
in {
  options.profiles.dnsFailover = {
    enable = lib.mkEnableOption "the role-based DNS resolver stack (HC-3)";

    role = lib.mkOption {
      type = lib.types.enum ["primary" "secondary"];
      default = "secondary";
      description = ''
        This host's role in the resolver group. Exactly one host is `primary`
        (frieren); every additional resolver is a `secondary`.
      '';
    };

    backend = lib.mkOption {
      type = lib.types.enum ["pihole" "blocky"];
      default = "pihole";
      description = ''
        Which resolver implements the zone on this host. `pihole` is unbound +
        pihole-ftl (filtering, web UI, per-query database); `blocky` is a single
        Go process with local records and the same blocklists, sized for a host
        that cannot carry the FTL stack.

        Both answer {option}`zone` and every entry in {option}`customRecords`
        and block {option}`blocklists`, so a client that falls back gets the
        answer it would have got from the primary. What blocky cannot do is
        dnsmasq's conditional forward (`server=/domain/…`), so tailnet names are
        the primary's job alone.
      '';
    };

    lanInterface = lib.mkOption {
      type = lib.types.str;
      example = "enp1s0";
      description = ''
        LAN interface Pi-hole FTL answers on. Also the interface DNS is opened
        on in the firewall and, when {option}`virtualIp` is set, the VRRP
        interface.
      '';
    };

    zone = lib.mkOption {
      type = lib.types.str;
      default = "frieren.lan";
      description = "Wildcard zone this resolver owns.";
    };

    zoneAddress = lib.mkOption {
      type = lib.types.str;
      default = "192.168.3.25";
      description = ''
        Address every name under {option}`zone` resolves to — the dnsmasq
        `address=/<zone>/<addr>` line.
      '';
    };

    resolvers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["192.168.3.25" "192.168.3.26"];
      description = ''
        Ordered resolver addresses clients should be configured with, primary
        first. Advisory: the module does not push these to clients. They exist so
        the runbook and `checks:dns:failover` read the group from one place.
      '';
    };

    hostFallbackResolvers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["100.123.145.53"];
      description = ''
        Resolver addresses this host itself uses after its own listener and the
        client-facing group. These are for the host as a DNS client, so they are
        not handed to LAN clients and do not need to answer {option}`zone`.
      '';
    };

    extraDnsmasqLines = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        Host-specific dnsmasq lines appended after the zone wildcard — the
        `interface=tailscale0` line, PXE proxyDHCP, conditional forwards. Kept
        as an input so the module never has to guess the host's policy. The
        `pihole` backend only: blocky has no equivalent escape hatch.
      '';
    };

    customRecords = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      example = {"eisen.lan" = "100.119.172.99";};
      description = ''
        Static A records every role in the group must answer the same way, as
        name → address. The `pihole` backend renders them as `address=` lines,
        the `blocky` backend as `customDNS.mapping` entries; this is why the
        option exists instead of raw dnsmasq lines — a secondary has to mirror
        the primary's records in its own dialect or it is not a failover.
      '';
    };

    blocklists = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        URLs the `blocky` backend blocks, so a failover returns the same answer
        for an ad domain as the primary. The `pihole` backend leaves lists to
        the host's {option}`services.pihole-ftl.lists`.
      '';
    };

    virtualIp = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "192.168.3.53";
      description = ''
        Optional VRRP virtual IP shared by the primary and its secondaries.
        When null, failover is client-side via {option}`resolvers`. Setting it
        enables keepalived and therefore requires {option}`virtualRouterId`.
      '';
    };

    virtualRouterId = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 1 255);
      default = null;
      description = ''
        VRRP router id shared by every host in the group. Required when
        {option}`virtualIp` is set; hosts that disagree on it are separate
        one-node groups and both become MASTER.
      '';
    };

    unicastPeers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        Peer resolver addresses for unicast VRRP. Preferred over multicast on a
        network that filters 224.0.0.18, which silently splits a multicast group.
      '';
    };

    primaryPriority = lib.mkOption {
      type = lib.types.ints.between 1 255;
      default = 150;
      description = "VRRP priority of the primary. Must exceed {option}`secondaryPriority`.";
    };

    secondaryPriority = lib.mkOption {
      type = lib.types.ints.between 1 255;
      default = 100;
      description = "VRRP priority of a secondary.";
    };
  };

  config = lib.mkIf cfg.enable {
    # The host resolves through a second server, with glibc's five-second wait
    # cut to one: a dead resolver is a failed query, never a restarted client.
    networking.nameservers = lib.mkDefault hostServers;
    services.resolved = lib.mkMerge [
      {
        enable = lib.mkDefault true;
        settings.Resolve = {
          DNS = lib.mkDefault (lib.concatStringsSep " " hostServers);
          FallbackDNS = lib.mkDefault "1.1.1.1 9.9.9.9";
        };
      }
      # blocky binds :53, so resolved's stub must go or the resolver never starts.
      (lib.mkIf useBlocky {settings.Resolve.DNSStubListener = "no";})
    ];
    environment.etc."resolv.conf".source = lib.mkForce (
      pkgs.writeText "resolv.conf" ''
        ${lib.concatMapStringsSep "\n" (s: "nameserver ${s}") hostServers}
        options timeout:1 attempts:1
      ''
    );

    # --- resolver core (pihole backend) ---------------------------------------
    services.unbound = lib.mkIf usePihole {
      enable = true;
      # Pi-hole forwards to this explicitly; unbound must not also grab the host
      # resolver stub, which would fight systemd-resolved.
      resolveLocalQueries = false;
      settings = {
        server = {
          interface = ["127.0.0.1@5335"];
          access-control = ["127.0.0.0/8 allow"];
          # The resolver hosts have no IPv6 uplink. With IPv6 enabled (the
          # default) unbound sends its recursion to the IPv6 root servers, gets
          # `module_event_noreply` for every one (the kernel has no route), and
          # SERVFAILs the lookup — the 2026-10-14 frieren outage. Recurse over
          # IPv4 only; AAAA records still resolve fine.
          do-ip6 = false;
          msg-cache-size = "32m";
          rrset-cache-size = "64m";
          infra-cache-numhosts = 10000;
          so-reuseport = true;
        };
        # Forward to fast, reliable upstream resolvers with local DNS caching
        # to prevent slow root iterations from timing out on LAN clients.
        forward-zone = [
          {
            name = ".";
            forward-addr = [
              "1.1.1.1"
              "9.9.9.9"
              "1.0.0.1"
              "149.112.112.112"
            ];
          }
        ];
      };
    };

    services.pihole-ftl = lib.mkIf usePihole {
      enable = true;
      settings = {
        dns = {
          queryLogging = true;
          upstreams = ["127.0.0.1#5335"];
          listeningMode = "ALL";
          interface = cfg.lanInterface;
          # Disable query rate-limiting so household traffic (Smart TVs, mobile
          # bursts, router proxying) is never REFUSED.
          rateLimit = {
            count = 0;
            interval = 60;
          };
        };
        database.maxDBdays = 31;
        # checks:resolver:loopback — un-pinned, the lo-bound anycast answer is 127.0.0.1
        reply.host = {
          force4 = true;
          IPv4 = cfg.zoneAddress;
        };
        # FTL 6 is an NTP client and server, and 6.7.1 has no single switch: the
        # keys are `ntp.ipv4.active`, `ntp.ipv6.active`, `ntp.sync.active` (a bare
        # `ntp.active` is silently ignored). Nothing in the fleet opens 123, so
        # the servers answer nobody, and the client only duplicates
        # systemd-timesyncd. A host that drops timesyncd must re-enable
        # `ntp.sync.active`: an unsynchronised resolver is the worse clock.
        ntp = {
          ipv4.active = false;
          ipv6.active = false;
          sync.active = false;
        };
        # The LAN interface MUST be listed explicitly. Any dnsmasq `interface=`
        # line switches it to interface-restricted listening, and
        # `listeningMode = "ALL"` makes pihole-FTL ignore `dns.interface` — so a
        # host whose `extraDnsmasqLines` only adds `interface=tailscale0` stops
        # answering the LAN entirely (the 2026-10-14 frieren DNS outage).
        misc.dnsmasq_lines =
          [
            "interface=${cfg.lanInterface}"
            "address=/${cfg.zone}/${cfg.zoneAddress}"
          ]
          ++ map (n: "address=/${n}/${cfg.customRecords.${n}}") (lib.attrNames cfg.customRecords)
          ++ cfg.extraDnsmasqLines;
      };
    };

    # --- resolver core (blocky backend) ---------------------------------------
    services.blocky = lib.mkIf useBlocky {
      enable = true;
      settings =
        {
          # `http` is OMITTED, not 0: in blocky 0.35 a port of 0 means "pick a
          # random free port" and the API starts anyway (measured 2026-10-27:
          # `HTTP = [::]:45471`). Omitting the key is what turns it off
          # (`HTTP = []`) — there is no UI to reach here, and a listener the
          # firewall happens not to open is still a listener.
          ports.dns = 53;
          # A resolver cannot look up its own upstreams through the resolver it
          # replaced. IP literals mean no lookup is required to start.
          bootstrapDns = [
            {upstream = "1.1.1.1";}
            {upstream = "9.9.9.9";}
          ];
          # IPv4 only, for the same reason the pihole backend recurses over
          # IPv4: the LAN uplink has no usable IPv6 path, and a resolver that
          # prefers AAAA SERVFAILs names (the 2026-10-14 outage class).
          connectIPVersion = "v4";
          # Public DoT only. Pointing the failover at the primary would make it
          # inherit the outage it exists to cover.
          upstreams.groups.default = [
            "https://one.one.one.one/dns-query"
            "https://dns.quad9.net/dns-query"
          ];
          # The zone this group owns, answered locally — never forwarded, so it
          # survives the primary being gone. Apex and wildcard both, because
          # clients ask for both.
          customDNS = {
            customTTL = "1h";
            mapping =
              {
                "${cfg.zone}" = cfg.zoneAddress;
                "*.${cfg.zone}" = cfg.zoneAddress;
              }
              // cfg.customRecords;
          };
          caching = {
            minTime = "5m";
            maxTime = "30m";
          };
          # No query log: the hosts that need this backend are the ones writing
          # to flash, and a log nobody reads is a write stream with a cost.
          queryLog.type = "none";
          log.level = "info";
        }
        // lib.optionalAttrs (cfg.blocklists != []) {
          blocking = {
            denylists.ads = cfg.blocklists;
            clientGroupsBlock.default = ["ads"];
            blockType = "zeroIp";
            # Serve immediately and load the lists behind it: a resolver whose
            # DNS waits for a list download is down at the exact moment it is
            # needed (measured on the appliance, 2026-10-26).
            loading = {
              strategy = "fast";
              refreshPeriod = "15m";
              downloads = {
                attempts = 5;
                cooldown = "5s";
              };
            };
          };
        };
    };

    # DNS is reachable on the LAN interface only; other interfaces (tailscale0,
    # a second LAN NIC) are the host's business, not this module's guess.
    #
    # VRRP opens from the firewall's start path, never keepalived's
    # `openFirewall`: its stop commands kill a reload, leaving INPUT dropping.
    # [[flake/policies.nix]] has the rule; docs/dns-failover.md the outage.
    networking.firewall = lib.mkMerge [
      {
        interfaces.${cfg.lanInterface} = {
          allowedTCPPorts = [53];
          allowedUDPPorts = [53];
        };
      }
      (lib.mkIf vrrpOn (
        if config.networking.nftables.enable
        then {
          extraInputRules = ''
            meta l4proto vrrp counter accept comment "profiles.dnsFailover"
          '';
        }
        else {
          extraCommands = ''
            ip46tables -A nixos-fw -p vrrp -m comment --comment "profiles.dnsFailover" -j ACCEPT
          '';
        }
      ))
    ];

    # --- optional VRRP failover -----------------------------------------------
    # Gated on BOTH values: emitting the instance with a null router id would hit
    # the option's type checker before the split-brain assertion could explain
    # itself. With this gate the incomplete config still evaluates, so the
    # `virtualIp without virtualRouterId` assertion below is the error you see.
    services.keepalived = lib.mkIf vrrpOn {
      enable = true;
      # Deliberately NOT `openFirewall`: see the firewall definition above. The
      # module's option also opens IPsec AH, which this group does not use.
      #
      # keepalived's default script user must exist or the track script is
      # rejected with "track script … not found, ignoring" (measured
      # 2026-10-27): the instance then runs with no health check at all, which
      # looks exactly like a healthy VIP holder.
      openFirewall = false;
      vrrpScripts.dns = {
        script = toString dnsProbe;
        interval = 5;
        timeout = 3;
        rise = 2;
        fall = 2;
        weight = -demoteWeight;
      };
      vrrpInstances.dns = {
        interface = cfg.lanInterface;
        state =
          if isPrimary
          then "MASTER"
          else "BACKUP";
        inherit (cfg) virtualRouterId unicastPeers;
        priority = vrrpPriority;
        virtualIps = [{addr = cfg.virtualIp;}];
        trackScripts = ["dns"];
      };
    };

    # Looked up by name in the VRRP instance above, so it is scoped with the
    # instance rather than declared for every host that imports this module.
    users.groups.keepalived_script = lib.mkIf vrrpOn {};
    users.users.keepalived_script = lib.mkIf vrrpOn {
      isSystemUser = true;
      group = "keepalived_script";
    };

    assertions = [
      {
        assertion = lib.length hostServers >= 2;
        message = ''
          profiles.dnsFailover: this host would resolve through one server
          (${lib.concatStringsSep ", " hostServers}). A dead resolver would then stall
          every local lookup; declare resolvers or a virtualIp so a second address
          is kept.
        '';
      }
      {
        assertion = cfg.zone != "" && !(lib.hasInfix "/" cfg.zone);
        message = "profiles.dnsFailover.zone must be a bare domain (no slash), got '${cfg.zone}'.";
      }
      {
        assertion = cfg.zoneAddress != "";
        message = "profiles.dnsFailover.zoneAddress must not be empty.";
      }
      {
        assertion = cfg.virtualIp == null || cfg.virtualRouterId != null;
        message = ''
          profiles.dnsFailover: virtualIp is set without virtualRouterId. Two
          hosts advertising the same address under different router ids are two
          one-node VRRP groups that both become MASTER — i.e. split brain.
        '';
      }
      {
        assertion = cfg.virtualRouterId == null || cfg.virtualIp != null;
        message = "profiles.dnsFailover.virtualRouterId has no effect without virtualIp.";
      }
      {
        # Multicast VRRP (224.0.0.18) is filtered on plenty of home gear, and
        # two nodes that cannot hear each other both elect themselves MASTER:
        # the same VIP on two MACs, an ARP fight, and a LAN-wide outage that
        # looks like the DNS server dying. Unicast peers make the group's
        # membership explicit, so this is required rather than optional
        # (frieren, 2026-10-27).
        assertion = cfg.virtualIp == null || cfg.unicastPeers != [];
        message = ''
          profiles.dnsFailover: virtualIp requires unicastPeers. Multicast VRRP
          silently splits brain on a network that filters 224.0.0.18, which puts
          one floating address on two MACs. List every peer's address.
        '';
      }
      {
        assertion = cfg.virtualIp == null || cfg.primaryPriority - demoteWeight < cfg.secondaryPriority;
        message = ''
          profiles.dnsFailover: the DNS track script's weight (-${toString demoteWeight})
          cannot demote the primary below the secondary
          (${toString cfg.primaryPriority} - ${toString demoteWeight} >= ${toString cfg.secondaryPriority}),
          so a dead resolver keeps the VIP and no client ever fails over. Lower
          primaryPriority, raise secondaryPriority, or both.
        '';
      }
      {
        assertion = cfg.primaryPriority > cfg.secondaryPriority;
        message = ''
          profiles.dnsFailover.primaryPriority (${toString cfg.primaryPriority})
          must exceed secondaryPriority (${toString cfg.secondaryPriority}), or a
          partition can promote a backup while the primary is still healthy.
        '';
      }
    ];
  };
}

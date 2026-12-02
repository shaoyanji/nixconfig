# The zone's second home, per docs/dns-failover.md: dnsmasq holds the wildcard and
# modules/net/dns/service-records.nix as local answers, forwards the rest to
# crab-hole retreated to loopback. task checks:dns:failover prints the pre-switch
# NOTE for delphi entries until this file is switched in on delphi.
{lib, ...}: let
  serviceRecords = import ../../modules/net/dns/service-records.nix;
  zone = "frieren.lan";
  zoneAddress = "192.168.3.25";
in {
  services.dnsmasq = {
    enable = true;
    # resolveLocalQueries would point resolv-file at generated upstreams carrying
    # 127.0.0.1 — a loop through this listener; hosts/delphi/configuration.nix
    # owns /etc/resolv.conf already.
    resolveLocalQueries = false;
    settings = {
      # no-resolv: the only upstream is crab-hole, or the host's own resolv.conf
      # loops back here — same trap as resolveLocalQueries above.
      no-resolv = true;
      server = ["127.0.0.1#5354"];
      # `address=/zone/…` covers apex and subdomains, mirroring what
      # modules/net/dns/failover.nix renders for the pihole backend.
      address =
        ["/${zone}/${zoneAddress}"]
        ++ map (n: "/${n}/${serviceRecords.${n}}") (lib.attrNames serviceRecords);
      cache-size = 1000;
    };
  };

  systemd.services.dnsmasq.after = ["crab-hole.service"];
}

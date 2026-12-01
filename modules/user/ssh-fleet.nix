# `user.ssh-fleet`: the fleet's ssh client shape as data.
#
# Three families of entries, all compiled from inventory.toml (never retype a
# host fact here):
#
#   1. `ssh <host>` for every active tailnet host — HostName pinned to the
#      tailscale IPv4, which never changes, so the entry survives a MagicDNS
#      hiccup. This is the same shape `ssh delphi` already had implicitly.
#   2. `ssh <domain>` for a NAT host's public fallback (lumi.bountystash.com →
#      the provider forward nat_ip:nat_ssh_port) — the tailnet stays primary,
#      this is the path when tailscaled is down.
#   3. `ssh vera` — vera sits behind LiveTerminal's relay and only lumi carries
#      the `lt` binary, so every other host pipes through `ssh lumi` into
#      `lt ssh proxy`. On lumi itself the proxy is direct. Authentication to
#      vera is plain fleet keys: /home/dev/.ssh/authorized_keys on vera carries
#      the canonical list (installed imperatively 2026-12-01; vera is a mutable
#      sandbox, redo after a vera rebuild).
{
  lib,
  fleetHost ? null,
  ...
}: let
  inventory = import ../../lib/inventory.nix {inherit lib;};
  userConstants = import ../global/user.nix;
  hosts = inventory.hosts;

  tailnetHosts = lib.filterAttrs (
    _: h:
      (h.status or "") == "active"
      && (h.network.tailscale or false)
      && (h.network.tailscale_ip or "") != ""
      && (h.kind or "") != "external"
  ) hosts;

  aliasFor = name: h:
    if (h.network.ssh_alias or "") != ""
    then h.network.ssh_alias
    else name;

  tailnetEntries =
    lib.mapAttrs' (name: h: {
      name = aliasFor name h;
      value = {
        HostName = h.network.tailscale_ip;
        User = userConstants.name;
      };
    })
    tailnetHosts;

  # NAT public fallback entries: `ssh <domain>` rides the provider forward.
  natEntries =
    lib.mapAttrs' (
      _: h: {
        name = h.network.domain;
        value =
          {
            HostName = h.network.nat_ip;
            User = userConstants.name;
          }
          // lib.optionalAttrs (h.network.nat_ssh_port != null) {
            Port = h.network.nat_ssh_port;
          };
      }
    )
    (lib.filterAttrs (
        _: h:
          (h.status or "") == "active"
          && (h.network.domain or "") != ""
          && (h.network.nat_ip or "") != ""
      )
      hosts);

  vera = hosts.vera.network.external_id or "";
  ltBin = "${userConstants.home}/.local/bin/lt";
  ltProxy = "'${ltBin}' ssh proxy ${vera}";
  veraEntries = lib.optionalAttrs (vera != "") {
    vera =
      {
        User = "dev";
        StrictHostKeyChecking = "accept-new";
      }
      // (
        if fleetHost == "lumi"
        then {
          # lumi carries the lt binary: no loopback hop.
          ProxyCommand = ltProxy;
        }
        else {
          # Every other host pipes through lumi, the fleet's one lt tunnel gate.
          ProxyCommand = "ssh -o BatchMode=yes lumi \"${ltProxy}\"";
        }
      );
  };
in {
  # On lumi, `lt ssh-config` owns ~/.ssh/config (the Include of
  # ~/.ssh/liveterminal.conf is what the `.lt.internal` aliases and every
  # `task vera:*` lane resolve through), so Home Manager must not rewrite that
  # file there. lumi's own `ssh vera` shape is already the direct lt path.
  programs.ssh = {
    enable = lib.mkDefault (fleetHost != "lumi");
    settings = tailnetEntries // natEntries // veraEntries;
  };
}

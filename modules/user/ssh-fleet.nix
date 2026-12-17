# Field truth: lib/inventory.nix; vera surface: taskfiles/vera.yml.
{
  self,
  lib,
  fleetHost ? null,
  ...
}: let
  inventory = import ../../lib/inventory.nix {inherit lib;};
  userConstants = import self.modules."global.user";
  hosts = inventory.hosts;

  tailnetHosts =
    lib.filterAttrs (
      _: h:
        (h.status or "")
        == "active"
        && (h.network.tailscale or false)
        && (h.network.tailscale_ip or "") != ""
        && (h.kind or "") != "external"
    )
    hosts;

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
        StrictHostKeyChecking = "accept-new";
      };
    })
    tailnetHosts;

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
          (h.status or "")
          == "active"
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
          ProxyCommand = ltProxy;
        }
        else {
          ProxyCommand = "ssh -o BatchMode=yes lumi \"${ltProxy}\"";
        }
      );
  };
in {
  programs.ssh = {
    enable = lib.mkDefault (fleetHost != "lumi");
    settings = tailnetEntries // natEntries // veraEntries;
  };
}

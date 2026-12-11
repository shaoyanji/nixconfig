{
  lib,
  systems,
  pkgsFor,
  self,
  inventory,
}:
# THE FLEET GATE AS FLAKE OUTPUTS — two shapes, because they answer different
# questions and one of them is expensive.
#
#   fleetHostChecks.<system>.<host>   one host, one attribute, one evaluation;
#                                    the nightly gate, one nix process per host.
#   fleetChecks.<system>              every active host as ONE derivation; CI's
#                                    shape, where the runner has the headroom.
#
# Membership is the compiled inventory (`status = "active"`, kind not `external`),
# never a host list. `fleetChecks` bounds the build, not the EVALUATION — resolving
# it forces every active host in the single evaluator that reads the flake, so it
# stays off a timer. Both build with THIS system's pkgs: an aarch64 host is judged
# from an x86_64 NAS.
# Measurements and the two-shape argument: docs/ci-pipeline.md
# §"The fleet gate, and why there are two shapes of it".
let
  perSystem = system: let
    pkgs = pkgsFor system;
    check = import ./host-check.nix {inherit lib pkgs;};
    active = lib.filterAttrs (_: host: host.status == "active" && host.kind != "external") inventory.hosts;
    configsFor = kind:
      {
        nixos = self.nixosConfigurations;
        darwin = self.darwinConfigurations;
        home = self.homeConfigurations;
      }
    .${
        kind
      };
    names = active |> builtins.attrNames |> lib.sort builtins.lessThan;
    checks =
      lib.listToAttrs
      <| map (
        name: let
          kind = active.${name}.kind;
        in {
          inherit name;
          value = check {
            host = name;
            inherit kind;
            cfg = (configsFor kind).${name}.config;
          };
        }
      )
      names;
  in {
    inherit pkgs checks names;
  };
in {
  fleetHostChecks = lib.genAttrs systems.work (system: (perSystem system).checks);

  fleetChecks = lib.genAttrs systems.work (
    system: let
      inherit (perSystem system) pkgs checks names;
    in
      pkgs.runCommand "fleet-checks-${system}" {buildInputs = lib.attrValues checks;} ''
        echo "${toString (builtins.length names)} active host(s): module system + assertions pass, compiled inventory resolves"
        touch $out
      ''
  );
}

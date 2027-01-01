{
  inputs,
  self,
  lib,
  inventory,
  # flake/host-inventory.nix — the composition registry, injected as a module arg
  hostInventory,
  # Every file under modules/, named (flake/nix-registry.nix), so a chain names
  # a feature list and the walk is the one list.
  moduleFiles,
}: let
  # lib/inventory.nix, injected into every chain: `_module.args` keeps a leaf
  # read lazy. Two modules, not one — the module system rejects `_module` at the
  # top level of a module that also declares `options`/`config`.
  #
  # `modules/global/user.nix` arrives as `user`, one name
  # (`.#modules."global.user"`), so a rename fails `checks.nix-registry`.
  #
  # `lib/systemd-jobs.nix` as `systemdJobs`: the same unnamed edge.
  appendModules = extra: mods: mods ++ extra;
  inventoryModules = [
    {
      _module.args = {
        inherit inventory hostInventory;
        user = import moduleFiles."global.user";
        systemdJobs = import self.nixFiles.lib."systemd-jobs.nix" {inherit lib;};
      };
    }
    # `nvidiaPkgs`: second pkgs set, lazy via `_module.args`.
    ({
      pkgs,
      config,
      ...
    }: {
      _module.args.nvidiaPkgs = import inputs.nixpkgs-nvidia {
        system = pkgs.stdenv.hostPlatform.system;
        config = {
          allowUnfree = true;
          nvidia.acceptLicense = true;
          cudaSupport = config.nixpkgs.config.cudaSupport or false;
          # forward host waivers (schneeeule gtk2: hosts/schneeeule/nvidia.nix)
          problems = config.nixpkgs.config.problems or {};
        };
      };
    })
    # hosts/delphi/paperless.nix use site — `cachePkgs` of the nixpkgs-cache input, the nvidiaPkgs shape.
    ({pkgs, ...}: {
      _module.args.cachePkgs = import inputs.nixpkgs-cache {
        system = pkgs.stdenv.hostPlatform.system;
        config.allowUnfree = true;
      };
    })
    {
      options.fleet.inventory = lib.mkOption {
        type = lib.types.attrs;
        readOnly = true;
        description = "Compiled fleet inventory from inventory.toml (lib/inventory.nix).";
      };
      config.fleet.inventory = inventory;
    }
    moduleFiles."global.sops-key-coverage"
  ];

  globalModules =
    inventoryModules
    |> appendModules [
      {
        system.configurationRevision = self.rev or self.dirtyRev or null;
      }
      moduleFiles.global
      moduleFiles."global.tailscale-policy"
      # pkgs.llm-agents.<name> from the flake's own packages, so cache.numtide.com
      # answers instead of a source build.
      {
        nixpkgs.overlays = [
          inputs.nur-repo.overlays.default
          (import self.nixFiles.overlays."molly-brown.nix")
          (import self.nixFiles.overlays."age-plugin-tpm-unbroken.nix")
          (final: _prev: {
            llm-agents = inputs.llm-agents.packages.${final.stdenv.hostPlatform.system};
            antigravity-cli = inputs.llm-agents.packages.${final.stdenv.hostPlatform.system}.antigravity-cli;
          })
        ];
      }
    ];
  # The Linux plumbing every NixOS-assembly feature shares: systemd policy,
  # Determinate Nix and HM integration. `nixos`/`containers` add sops+nix-index;
  # `demo` takes the same floor without them.
  linuxSupport = [
    moduleFiles."global.linux-systemd"
    moduleFiles."global.determinate-nix"
    inputs.home-manager.nixosModules.default
  ];

  nixosSupport =
    linuxSupport
    ++ [
      inputs.sops-nix.nixosModules.sops
      inputs.nix-index-database.nixosModules.nix-index
    ];

  # One input edge, shared by `disko` and `impermanence`.
  diskoSupport = [
    inputs.disko.nixosModules.default
  ];

  hmSharedModulesHome =
    inventoryModules
    |> appendModules [
      inputs.sops-nix.homeManagerModules.sops
      inputs.nix-index-database.homeModules.nix-index
      # `fleetHost` from flake/outputs.nix carries `.#homeAgents.<host>`.
      moduleFiles."user.ai.home-agents"
      moduleFiles."user.task-shim"
      # The host's own `hmModules` entry; empty means the floor alone.
      moduleFiles."global.hm-inventory-role"
    ];
in rec {
  inherit globalModules hmSharedModulesHome inventoryModules appendModules;

  # A host is a list of named features, not one of seven chains:
  # `features = ["base" "nixos" "dms"]` IS the desktop chain, in that order.
  # The `globalModules*` names below are derived, so `flake/host-inventory.nix`
  # and every `hosts/*` file keep working unchanged.
  featureModules = {
    # The floor: injection only. netbook names it so
    # `features` is never empty.
    inventory = inventoryModules;

    # inventory + configurationRevision + modules/global/global.nix + overlays.
    base = globalModules;

    microvm = [inputs.microvm.nixosModules.microvm];

    # The NixOS kernel of a desktop or VM host, over the shared support list.
    # nushell ABI drift: `task checks:nushell:abi`.
    nixos = [moduleFiles."global.home-manager-shared"] ++ nixosSupport;

    # Dux shell: compositor, greeter and Quickshell session, imported as a unit.
    dms = [
      inputs.dms.nixosModules.dank-material-shell
      # Greeter from its own repo; the option is programs.dms-greeter.
      inputs.dank-greeter.nixosModules.default
      moduleFiles."global.dms"
    ];

    impermanence =
      [inputs.impermanence.nixosModules.impermanence]
      ++ diskoSupport
      ++ [moduleFiles."global.impermanence"];

    # disko without impermanence: partitioned, still a persistent root.
    disko = diskoSupport;

    # A container/WSL host: global.noDE instead of the desktop baseline.
    containers = [moduleFiles."global.noDE"] ++ nixosSupport;

    demo = [moduleFiles."global.demo"] ++ linuxSupport;

    macos = [
      moduleFiles."global.macos"
      inputs.nix-homebrew.darwinModules.nix-homebrew
      inputs.home-manager.darwinModules.default
      inputs.sops-nix.darwinModules.sops
    ];

    # Standalone home-manager: their own pkgs, so modules/global/global.nix never
    # applies. The unfree policy is restated here or antigravity-cli fails eval.
    home =
      hmSharedModulesHome
      |> appendModules [
        {
          nixpkgs.config.allowUnfree = true;
          nixpkgs.overlays = [
            inputs.nur-repo.overlays.default
            inputs.llm-agents.overlays.shared-nixpkgs
          ];
        }
      ];
  };

  # `modules` is what a `hosts/*.nix` file used to contribute by hand.
  mkHost = {
    features,
    modules ? [],
  }:
    features
    |> lib.concatMap (f: featureModules.${f})
    |> appendModules modules;

  # The one place a host's module list is assembled: `features` is the chain as
  # data, `modules` its own additions, so an edit lands on exactly one host.
  hostModules = h:
    mkHost {
      features = h.features or [];
      modules = h.modules or [];
    };

  # The six chain names as DATA, projected by `task docs:build`
  # ([[flake/policies.nix#generated-not-tracked]]); a host never imports a chain
  # by name — `mkHost`/`hostModules` is the only composer.
  chainFeatures = {
    globalModulesNixos = ["base" "nixos" "dms"];
    globalModulesImpermanence = ["base" "nixos" "dms" "impermanence"];
    globalModulesMacos = ["base" "macos"];
    globalModulesContainers = ["base" "containers"];
    globalModulesDemo = ["base" "demo"];
    globalModulesHome = ["home"];
  };
}

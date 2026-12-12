{
  pkgs,
  lib ? pkgs.lib,
}: let
  dsl = import ./dsl.nix {inherit lib;};
  components = import ./components.nix {inherit dsl lib;};
  build = import ./build.nix {inherit pkgs lib dsl;};

  experiments = import ./experiments.nix;

  pages = [
    (import ./pages/landing.nix {inherit dsl components experiments;})
    (import ./pages/type-specimen.nix {inherit dsl components;})
    (import ./pages/pipe-template.nix {inherit dsl components;})
  ];
in
  build.buildSite {
    name = "lumi-html-experiments";
    inherit pages;
  }

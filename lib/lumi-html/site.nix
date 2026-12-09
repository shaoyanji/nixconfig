{
  pkgs,
  lib ? pkgs.lib,
}: let
  dsl = import ./dsl.nix {inherit lib;};
  components = import ./components.nix {inherit dsl lib;};
  build = import ./build.nix {inherit pkgs lib dsl;};

  experiments = [
    {
      number = "01";
      title = "Type specimen";
      slug = "type-specimen";
      route = "/experiments/type-specimen/";
      status = "live";
      summary = "The Ryoku print-for-screen system as a working specimen: serif display, mono signage, hairlines, sheet rows and one periwinkle signal.";
    }
    {
      number = "02";
      title = "Pipe template";
      slug = "pipe-template";
      route = "/experiments/pipe-template/";
      status = "live";
      summary = "The copy-ready Nix module shape: small HTML components composed left-to-right with the pipe operator, then rendered as one cached derivation.";
    }
  ];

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

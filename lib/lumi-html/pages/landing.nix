{
  dsl,
  components,
  experiments,
}: let
  inherit (dsl) el text;

  cards =
    experiments
    |> map components.experimentCard
    |> components.grid;
in
  components.document {
    title = "lumi · HTML experiments";
    route = "index.html";
    description = "A Ryoku-styled landing page for small HTML experiments, authored as Nix modules and built incrementally.";
    body = [
      (el "header" {} [
        (el "div" {class = "kicker";} [
          (el "span" {class = "eyebrow";} [(text "lumi/bountystash · 実")])
          (el "span" {class = "micro";} [(text "html laboratory")])
        ])
        (el "h1" {} [(text "HTML experiments, compiled as data.")])
        (el "p" {class = "lead";} [
          (text "A landing rail for small prototypes: one Nix module per page, one cached derivation per page, and one quiet static edge on lumi.")
        ])
        (el "div" {class = "btn-row";} [
          (el "a" {
            class = "btn btn-primary";
            href = "/experiments/type-specimen/";
          } [(text "open the specimen")])
          (el "a" {
            class = "btn btn-ghost";
            href = "/experiments/pipe-template/";
          } [(text "read the template")])
        ])
      ])

      (el "section" {} [
        (components.sectionHead "01" "Experiments" "実")
        cards
      ])

      (el "section" {} [
        (components.sectionHead "02" "Build lane" "形")
        (components.sheet [
          {
            k = "surface";
            v = [(text "lumi.bountystash.com")];
          }
          {
            k = "flake output";
            v = [(el "code" {} [(text ".#legacyPackages.x86_64-linux.sites.lumi-html-experiments")])];
          }
          {
            k = "origin";
            v = [(text "shaoyanji/nixconfig")];
          }
          {
            k = "shape";
            v = [(text "page modules → cached derivations → link farm")];
          }
        ])
        (components.entry "author" "One module per page" [
          (text "A new experiment starts as a small Nix file. It returns a page value; it does not edit the server or a checked-out public directory.")
        ])
        (components.entry "cache" "One derivation per page" [
          (text "Pages render into separate store derivations. The site root is a cheap link farm, so existing pages stay cached when a new module joins.")
        ])
        (components.entry "publish" "Activation is the deploy" [
          (text "Home Manager links the built tree under ~/public/lumi. Traefik and cloudflared already own the public edge.")
        ])
      ])

      (components.bone "next" "Write the page module. Let Nix remember the rest." [
        (text "The experiment index grows by registering another page value; old pages do not need to render again.")
      ])

      (el "footer" {} [
        (el "span" {class = "micro";} [(text "lumi edge · static html")])
        (el "span" {class = "micro";} [(text "ryoku/nixos edition")])
      ])
    ];
  }

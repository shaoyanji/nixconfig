{
  dsl,
  lib,
}: let
  inherit (dsl) el text;
in rec {
  fontHref = "https://fonts.googleapis.com/css2?family=Fraunces:opsz,wght@9..144,300;9..144,400&family=Noto+Sans+JP:wght@400&family=Space+Grotesk:wght@400;500&family=Space+Mono:wght@400&display=swap";

  headAssets = [
    (dsl.meta {
      name = "theme-color";
      content = "#0b0c1b";
    })
    (dsl.link {
      rel = "preconnect";
      href = "https://fonts.googleapis.com";
    })
    (dsl.link {
      rel = "preconnect";
      href = "https://fonts.gstatic.com";
      crossorigin = true;
    })
    (dsl.stylesheet fontHref)
    (dsl.stylesheet "/assets/ryoku.css")
  ];

  document = spec:
    dsl.page {
      inherit (spec) title route description;
      body = [];
      head = [];
    }
    |> dsl.withHead headAssets
    |> dsl.withBody [
      (el "div" {class = "wrap";} spec.body)
    ];

  sectionHead = number: title: jp:
    el "div" {class = "sec-head";} [
      (el "span" {class = "eyebrow";} [(text number)])
      (el "h2" {} [(text title)])
      (el "span" {
        class = "jp";
        aria-hidden = "true";
      } [(text jp)])
    ];

  sheet = rows:
    el "div" {class = "sheet";} (
      map (
        row:
          el "div" {class = "sheet-row";} [
            (el "span" {class = "k";} [(text row.k)])
            (el "span" {class = "v";} row.v)
          ]
      )
      rows
    );

  badge = live: label:
    el "span" {class = "badge" + lib.optionalString live " live";} [
      (el "i" {} [])
      (text label)
    ];

  cell = attrs: children: el "div" ({class = "cell";} // attrs) children;

  grid = children: el "div" {class = "grid";} children;

  experimentCard = experiment:
    cell {} [
      (el "span" {class = "label";} [(text experiment.number)])
      (el "h3" {} [(text experiment.title)])
      (el "p" {} [(text experiment.summary)])
      (el "p" {class = "micro";} [
        (
          if experiment.status == "live"
          then el "a" {href = experiment.route;} [(text experiment.route)]
          else text experiment.status
        )
      ])
    ];

  entry = meta: title: body:
    el "article" {class = "entry";} [
      (el "div" {class = "entry-head";} [
        (el "h3" {} [(text title)])
        (el "span" {class = "micro";} [(text meta)])
      ])
      (el "p" {} body)
    ];

  codeBlock = code:
    el "pre" {class = "code-block";} [
      (el "code" {} [(text code)])
    ];

  bone = eyebrow: title: body:
    el "div" {class = "bone";} [
      (el "span" {class = "eyebrow";} [(text eyebrow)])
      (el "h3" {} [(text title)])
      (el "p" {} body)
    ];
}

{
  dsl,
  components,
  title,
  route,
  number,
  summary,
}: let
  inherit (dsl) el text;
  pipeExample = ''
    cards =
      experiments
      |> map components.experimentCard
      |> components.grid;
  '';
in
  components.document {
    inherit title route;
    description = summary;
    body = [
      (el "header" {} [
        (el "div" {class = "kicker";} [
          (el "span" {class = "eyebrow";} [(text "experiment ${number} · 形")])
          (el "span" {class = "micro";} [(components.badge true "live")])
        ])
        (el "h1" {} [(text title)])
        (el "p" {class = "lead";} [(text summary)])
        (el "div" {class = "btn-row";} [
          (el "a" {
            class = "btn btn-primary";
            href = "/";
          } [(text "back to index")])
        ])
      ])

      (el "section" {} [
        (components.sectionHead "01" "Template" "形")
        (el "p" {class = "lead";} [
          (text "The authoring shape is a left-to-right pipeline: data first, transformations after it. The same shape renders the cards on the landing page.")
        ])
        (components.codeBlock pipeExample)
      ])

      (el "section" {} [
        (components.sectionHead "02" "Growth rule" "増")
        (components.entry "module" "Copy the shape, not the site" [
          (text "A new experiment is a page module with its own route, title and body. Registration adds it to the experiment index; the page derivation remains independent.")
        ])
        (components.entry "cache" "Change one page, keep the rest" [
          (text "The builder writes one store derivation per page and joins their outputs. That is the incrementality contract for this small host.")
        ])
      ])

      (el "footer" {} [
        (el "span" {class = "micro";} [(text "experiment ${number}")])
        (el "a" {href = "/";} [(text "index")])
      ])
    ];
  }

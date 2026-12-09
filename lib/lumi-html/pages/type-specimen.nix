{
  dsl,
  components,
}: let
  inherit (dsl) el text;
in
  components.document {
    title = "type specimen · lumi html experiments";
    route = "/experiments/type-specimen/";
    description = "A Ryoku type and component specimen for lumi HTML experiments.";
    body = [
      (el "header" {} [
        (el "div" {class = "kicker";} [
          (el "span" {class = "eyebrow";} [(text "experiment 01 · 型")])
          (el "span" {class = "micro";} [(components.badge true "live")])
        ])
        (el "h1" {} [(text "Print for screens, on a very small edge.")])
        (el "p" {class = "lead";} [
          (text "Fraunces carries the statement, Space Grotesk carries the reading text, and Space Mono signs the shelves. The structure is hairline rules; there are no cards in the SaaS sense and no shadows.")
        ])
        (el "div" {class = "btn-row";} [
          (el "a" {
            class = "btn btn-primary";
            href = "/";
          } [(text "back to index")])
          (el "a" {
            class = "btn btn-ghost";
            href = "/experiments/pipe-template/";
          } [(text "next experiment")])
        ])
      ])

      (el "section" {} [
        (components.sectionHead "01" "Sheet" "表")
        (components.sheet [
          {
            k = "paper";
            v = [(text "#0b0c1b")];
          }
          {
            k = "signal";
            v = [(text "#9299d3")];
          }
          {
            k = "measure";
            v = [(text "1240px maximum · 68ch reading text")];
          }
          {
            k = "depth";
            v = [(text "rules, tint and one inverted band")];
          }
        ])
      ])

      (el "section" {} [
        (components.sectionHead "02" "Components" "品")
        (components.grid [
          (components.cell {} [
            (el "span" {class = "label";} [(text "row groups")])
            (el "h3" {} [(text "Hairlines carry structure.")])
            (el "p" {} [(text "A block begins with a rule, not a filled panel. Weight tells the reader where it sits in the hierarchy.")])
          ])
          (components.cell {} [
            (el "span" {class = "label";} [(text "mono signage")])
            (el "h3" {} [(text "Labels stay small and wide.")])
            (el "p" {} [(text "Uppercase belongs to the mono face. Serif headings remain sentence case.")])
          ])
          (components.cell {} [
            (el "span" {class = "label";} [(text "one signal")])
            (el "h3" {} [(text "Periwinkle is spent once.")])
            (el "p" {} [(text "The signal marks the primary action or live state. Links stay ink with an underline.")])
          ])
        ])
      ])

      (el "footer" {} [
        (el "span" {class = "micro";} [(text "experiment 01")])
        (el "a" {href = "/";} [(text "index")])
      ])
    ];
  }

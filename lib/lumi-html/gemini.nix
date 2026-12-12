{
  pkgs,
  lib ? pkgs.lib,
}: let
  experiments = import ./experiments.nix;

  join = lines: (lines |> lib.concatStringsSep "\n") + "\n";
  link = url: label: "=> ${url} ${label}";
  bullet = text: "* ${text}";

  indexDoc = join (
    [
      "# lumi · HTML experiments"
      ""
      "lumi/bountystash · html laboratory"
      ""
      "HTML experiments, compiled as data. A landing rail for small prototypes: one Nix module per page, one cached derivation per page, and one quiet static edge on lumi."
      ""
      "## 01 · Experiments"
      ""
    ]
    ++ (experiments
      |> lib.concatMap (exp: [
        (link exp.route "${exp.number} · ${exp.title} [${exp.status}]")
        exp.summary
        ""
      ]))
    ++ [
      "## 02 · Build lane"
      ""
      (bullet "surface — lumi.bountystash.com (HTTPS) · lumi.cloudforest-kardashev.ts.net (Gemini, tailnet :1965)")
      (bullet "flake output — .#legacyPackages.x86_64-linux.sites.lumi-gemini-capsule")
      (bullet "origin — shaoyanji/nixconfig")
      (bullet "shape — page modules -> cached derivations -> link farm")
      ""
      "### One module per page"
      ""
      "A new experiment starts as a small Nix file. It returns a page value; it does not edit the server or a checked-out public directory."
      ""
      "### One derivation per page"
      ""
      "Pages render into separate store derivations. The site root is a cheap link farm, so existing pages stay cached when a new module joins."
      ""
      "### Activation is the deploy"
      ""
      "Home Manager links the built trees under ~/public/lumi and ~/public/lumi-gemini."
      ""
      "## Elsewhere"
      ""
      (link "https://lumi.bountystash.com/" "lumi.bountystash.com (HTTPS)")
      ""
      "lumi edge · static gemtext · ryoku/nixos edition"
    ]
  );

  typeSpecimenDoc = join [
    "# Print for screens, on a very small edge."
    ""
    "experiment 01 · live"
    ""
    "Fraunces carries the statement, Space Grotesk carries the reading text, and Space Mono signs the shelves. The structure is hairline rules; there are no cards in the SaaS sense and no shadows."
    ""
    (link "/" "back to index")
    (link "/experiments/pipe-template/" "next experiment")
    ""
    "## 01 · Sheet"
    ""
    (bullet "paper — #0b0c1b")
    (bullet "signal — #9299d3")
    (bullet "measure — 1240px maximum · 68ch reading text")
    (bullet "depth — rules, tint and one inverted band")
    ""
    "## 02 · Components"
    ""
    "### Row groups — Hairlines carry structure."
    ""
    "A block begins with a rule, not a filled panel. Weight tells the reader where it sits in the hierarchy."
    ""
    "### Mono signage — Labels stay small and wide."
    ""
    "Uppercase belongs to the mono face. Serif headings remain sentence case."
    ""
    "### One signal — Periwinkle is spent once."
    ""
    "The signal marks the primary action or live state. Links stay ink with an underline."
    ""
    (link "/" "index")
  ];

  pipeTemplateDoc = join [
    "# Pipe template"
    ""
    "experiment 02 · live"
    ""
    "A copy-ready Nix authoring shape for HTML experiments: small components, pipe-operator composition, independent cached pages."
    ""
    (link "/" "back to index")
    ""
    "## 01 · Template"
    ""
    "The authoring shape is a left-to-right pipeline: data first, transformations after it. The same shape renders the cards on the landing page."
    ""
    "```nix"
    "cards ="
    "  experiments"
    "  |> map components.experimentCard"
    "  |> components.grid;"
    "```"
    ""
    "## 02 · Growth rule"
    ""
    "### Copy the shape, not the site"
    ""
    "A new experiment is a page module with its own route, title and body. Registration adds it to the experiment index; the page derivation remains independent."
    ""
    "### Change one page, keep the rest"
    ""
    "The builder writes one store derivation per page and joins their outputs. That is the incrementality contract for this small host."
    ""
    (link "/" "index")
  ];

  pages = [
    {
      path = "index.gmi";
      content = indexDoc;
    }
    {
      path = "experiments/type-specimen/index.gmi";
      content = typeSpecimenDoc;
    }
    {
      path = "experiments/pipe-template/index.gmi";
      content = pipeTemplateDoc;
    }
  ];
in
  pkgs.symlinkJoin {
    name = "lumi-gemini-capsule";
    paths = pages |> map (p: pkgs.writeTextDir p.path p.content);
    meta.description = "lumi HTML experiments projected as a Gemini capsule";
    postBuild = ''
      failures=0
      while IFS= read -r -d "" file; do
        while IFS= read -r target; do
          target=''${target%%#*}
          [ -n "$target" ] || continue
          rel=''${target#/}
          if [ -z "$rel" ]; then
            if [ ! -e "$out/index.gmi" ]; then
              echo "broken root link: $file -> $target" >&2
              failures=$((failures + 1))
            fi
          elif [ -d "$out/$rel" ]; then
            if [ ! -e "$out/$rel/index.gmi" ]; then
              echo "broken directory link: $file -> $target" >&2
              failures=$((failures + 1))
            fi
          elif [ ! -e "$out/$rel" ]; then
            echo "broken link: $file -> $target" >&2
            failures=$((failures + 1))
          fi
        done < <(awk '$1 == "=>" && $2 ~ /^\// {print $2}' "$file")
      done < <(find -L "$out" -type f -name '*.gmi' -print0)
      [ "$failures" -eq 0 ] || exit 1
      printf 'lumi-gemini: %s gmi files linked\n' "$(find -L "$out" -type f -name '*.gmi' | wc -l)"
    '';
  }

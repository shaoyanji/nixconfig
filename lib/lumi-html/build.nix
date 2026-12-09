{
  pkgs,
  lib,
  dsl,
}: let
  render = dsl.renderPage;

  hasExtension = route: builtins.match ".*\\.[^/]+$" route != null;

  normalizeRoute = route: let
    cleaned = lib.removePrefix "/" route;
  in
    if cleaned == ""
    then "index.html"
    else if lib.hasSuffix "/" cleaned
    then "${cleaned}index.html"
    else if hasExtension cleaned
    then cleaned
    else "${cleaned}/index.html";

  pagePackage = page: pkgs.writeTextDir (normalizeRoute page.route) (render page);

  assetPackage = pkgs.writeTextDir "assets/ryoku.css" (builtins.readFile ./ryoku.css);
in {
  inherit normalizeRoute pagePackage;

  buildSite = {
    name,
    pages,
  }: let
    routes = map (page: normalizeRoute page.route) pages;
  in
    assert lib.assertMsg (routes == lib.unique routes) "lumi-html: two pages claim the same route";
      pkgs.symlinkJoin {
        inherit name;
        paths = [assetPackage] ++ map pagePackage pages;
        postBuild = ''
          failures=0
          while IFS= read -r -d "" file; do
            while IFS= read -r href; do
              target=''${href%%#*}
              [ -n "$target" ] || continue
              case "$target" in
                //*) continue ;;
              esac
              rel=''${target#/}
              if [ -d "$out/$rel" ]; then
                if [ ! -e "$out/$rel/index.html" ]; then
                  echo "broken directory link: $file -> $href" >&2
                  failures=$((failures + 1))
                fi
              elif [ ! -e "$out/$rel" ]; then
                echo "broken link: $file -> $href" >&2
                failures=$((failures + 1))
              fi
            done < <(grep -oE '(href|src)="/[^"]*"' "$file" | cut -d'"' -f2 || true)
          done < <(find -L "$out" -type f -name '*.html' -print0)
          [ "$failures" -eq 0 ] || exit 1
          printf 'lumi-html: %s html files linked\n' "$(find -L "$out" -type f -name '*.html' | wc -l)"
        '';
      };
}

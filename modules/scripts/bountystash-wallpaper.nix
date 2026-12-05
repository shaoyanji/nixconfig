# modules/scripts/bountystash-wallpaper.nix — shared dwl/niri Cloudinary webpull wallpaper lane.
{pkgs}:
pkgs.writeShellApplication {
  name = "bountystash-wallpaper";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    findutils
    jq
    procps
    swaybg
  ];
  text = ''
    set -euo pipefail

    manifest_url="''${BOUNTYSTASH_MANIFEST_URL:-https://bountystash-assets.pages.dev/manifest.json}"
    cache_dir="''${XDG_CACHE_HOME:-$HOME/.cache}/bountystash-wallpaper"
    manifest="$cache_dir/manifest.json"
    img="$cache_dir/current.jpg"
    state="$cache_dir/index"
    fallback_color="''${BOUNTYSTASH_FALLBACK_COLOR:-#1e1e2e}"
    mode="''${1:-daily}"

    mkdir -p "$cache_dir"

    refresh_manifest() {
      local tmp="$manifest.tmp.$$"
      if curl -fsSL --max-time 20 "$manifest_url" -o "$tmp" && jq -e '.assets | length > 0' "$tmp" >/dev/null 2>&1; then
        mv -f "$tmp" "$manifest"
      else
        rm -f "$tmp"
      fi
    }

    if [ ! -s "$manifest" ] || [ "$mode" = "--refresh" ] || [ -n "$(find "$manifest" -mmin +360 2>/dev/null || true)" ]; then
      refresh_manifest
    fi

    apply_wallpaper() {
      pkill -x swaybg 2>/dev/null || true
      if [ -s "$img" ]; then
        nohup swaybg -m fill -i "$img" >/dev/null 2>&1 &
      else
        nohup swaybg -c "$fallback_color" >/dev/null 2>&1 &
      fi
    }

    if [ ! -s "$manifest" ]; then
      apply_wallpaper
      exit 0
    fi

    mapfile -t urls < <(
      jq -r '
        [
          .assets[]
          | select(
              ((.lane // "") | test("wall|bg|desktop|scene"; "i"))
              or (
                (.shape // "")
                | test("^[0-9]+x[0-9]+$")
                and ((split("x") | map(tonumber)) as $d | ($d[0] > $d[1]) and ($d[0] >= 1280))
              )
            )
          | (.enhanced // .url // empty)
        ] as $walls
        | (if ($walls | length) > 0 then $walls else [.assets[] | (.enhanced // .url // empty)] end)
        | .[]
      ' "$manifest"
    )

    count="''${#urls[@]}"
    if [ "$count" -eq 0 ]; then
      apply_wallpaper
      exit 0
    fi

    if [ "$mode" = "--next" ]; then
      prev="$(cat "$state" 2>/dev/null || echo 0)"
      idx=$(( (prev + 1) % count ))
    else
      day_num="$(date +%Y%m%d)"
      idx=$(( 10#$day_num % count ))
    fi
    printf '%s\n' "$idx" >"$state"

    target="''${urls[$idx]}"
    tmp_img="$img.tmp.$$"
    if curl -fsSL --max-time 30 "$target" -o "$tmp_img" && [ -s "$tmp_img" ]; then
      mv -f "$tmp_img" "$img"
    else
      rm -f "$tmp_img"
    fi

    apply_wallpaper
  '';
}

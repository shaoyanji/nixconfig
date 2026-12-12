{
  pkgs,
  lib ? pkgs.lib,
  inventory,
}: let
  host = inventory.compiled.hosts.vera;
  join = lines: (lines |> lib.concatStringsSep "\n") + "\n";
  link = url: label: "=> ${url} ${label}";
  bullet = text: "* ${text}";

  indexDoc = join (
    [
      "# ${host.hostname} · ${host.role}"
      ""
      host.status_detail
      ""
      "## 01 · Host"
      ""
      (bullet "hostname — ${host.hostname}")
      (bullet "tailnet — ${host.hostname}.cloudforest-kardashev.ts.net (${host.network.tailscale_ip}, port 1965)")
      (bullet "hardware — ${host.hardware.cpu} · ${host.hardware.ram} · ${host.hardware.storage_layout}")
      (bullet "runtime — ${host.software.module_chain}")
      (bullet "compute tier — ${host.persona.compute_tier}")
      ""
      "## 02 · Services"
      ""
    ]
    ++ (host.software.key_services |> map bullet)
    ++ [
      ""
      "## 03 · Allowed tasks"
      ""
    ]
    ++ (host.persona.allowed_tasks |> map bullet)
    ++ [
      ""
      "## 04 · Constraints"
      ""
    ]
    ++ (host.persona.constraints |> map bullet)
    ++ [
      ""
      "## Fleet capsules"
      ""
      (link "gemini://lumi.cloudforest-kardashev.ts.net/" "lumi (tailnet :1965)")
      (link "gemini://delphi.cloudforest-kardashev.ts.net:1966/" "delphi (tailnet :1966)")
      (link "gemini://delphi.bountystash.com/" "delphi (public :1965)")
      (link "gemini://gemini.frieren.lan/" "frieren (LAN :1965)")
      ""
      "vera edge · static gemtext · compiled from inventory.toml"
    ]
  );
in
  pkgs.symlinkJoin {
    name = "vera-gemini-capsule";
    paths = [(pkgs.writeTextDir "index.gmi" indexDoc)];
    meta.description = "vera sandbox status and fleet links as a Gemini capsule";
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
      printf 'vera-gemini: %s gmi files linked\n' "$(find -L "$out" -type f -name '*.gmi' | wc -l)"
    '';
  }

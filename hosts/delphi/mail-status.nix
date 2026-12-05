{pkgs, ...}: {
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "delphi-mail";
      runtimeInputs = with pkgs; [
        coreutils
        curl
        jq
        systemd
      ];
      text = ''
        set -u

        printf 'delphi-mail · %s\n' "$(date -Is)"

        if [ -s /var/lib/fleet-sentinel/www/status.json ]; then
          jq -r '.queue | "queue: person=\(.open_person // "?") action=\(.open_action // "?") unmatched-fresh=\(.unmatched_fresh // "?") newest-mail=\(.newest_mail_age_h // "?")h week=\(.prior_week_mails // "?")"' /var/lib/fleet-sentinel/www/status.json
        else
          printf 'queue: sentinel status.json missing\n'
        fi

        facets="$(curl -sS --max-time 5 http://127.0.0.1:8085/api/atlas-facets 2>/dev/null || true)"
        if [ -n "$facets" ]; then
          printf '%s' "$facets" | jq -r '.[0] | "archive: \(.letters // "?") letters · inbox \(.inbox // "?") · queued \(.queued // "?") · untagged \(.untagged // "?")"'
          printf '%s' "$facets" | jq -r '.[0] | "boxes: " + ([.boxes[]? | "\(.box)=\(.letters)"] | join(" "))'
          printf '%s' "$facets" | jq -r '.[0] | "categories: " + ([.categories[:6][]? | "\(.category)=\(.letters)"] | join(" "))'
        else
          printf 'archive: atlas-facets unreachable\n'
        fi

        drain_state="$(systemctl is-active mail-atlas-drain.timer 2>/dev/null || true)"
        drain_next="$(systemctl show mail-atlas-drain.timer -p NextElapseUSecRealtime --value 2>/dev/null || true)"
        drain_result="$(systemctl show mail-atlas-drain.service -p Result --value 2>/dev/null || true)"
        import_result="$(systemctl show email-archive-import.service -p Result --value 2>/dev/null || true)"
        printf 'drain: timer=%s next=%s last-result=%s · import-result=%s\n' \
          "''${drain_state:-missing}" "''${drain_next:-?}" "''${drain_result:-?}" "''${import_result:-?}"
      '';
    })
  ];
}

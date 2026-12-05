{pkgs, ...}: {
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "delphi-status";
      runtimeInputs = with pkgs; [
        coreutils
        curl
        gawk
        jq
        procps
        systemd
      ];
      text = ''
        set -u

        unit_state() {
          state="$(systemctl is-active "$1" 2>/dev/null || true)"
          if [ -z "$state" ]; then
            state="missing"
          fi
          printf '%s' "$state"
        }

        probe() {
          label="$1"
          url="$2"
          result="$(curl -sS -o /dev/null --max-time 3 -w '%{http_code} %{time_total}s' "$url" 2>/dev/null || true)"
          if [ -z "$result" ]; then
            result="unreachable"
          fi
          printf '  %-24s %s\n' "$label" "$result"
        }

        load="$(cut -d' ' -f1-3 /proc/loadavg)"
        mem="$(free -m | awk 'NR == 2 { printf "%s/%sMiB", $3, $2 }')"
        disk="$(df -h / | awk 'NR == 2 { printf "%s used, %s free", $5, $4 }')"
        failed_count="$(systemctl list-units --failed --no-legend --no-pager 2>/dev/null | wc -l | tr -d ' ')"

        printf 'delphi-status · %s\n' "$(date -Is)"
        printf 'load: %s · memory: %s · root: %s · failed units: %s\n' "$load" "$mem" "$disk" "$failed_count"

        if [ -s /var/lib/fleet-sentinel/www/status.json ]; then
          jq -r '"sentinel: \(.state // "?") · ts \(.ts // "?") · generation \(.generation_age_h // "?")h · psi io=\(.psi.io // "?") mem=\(.psi.memory // "?") · queue person=\(.queue.open_person // "?") action=\(.queue.open_action // "?")"' /var/lib/fleet-sentinel/www/status.json
        else
          printf 'sentinel: status.json missing\n'
        fi

        printf '\nunits\n'
        for unit in \
          nginx.service \
          zettel-graph.service \
          zettel-graph-sync.timer \
          npgsqlrest.service \
          mail-atlas-drain.timer \
          redis-searx.service \
          redis-paperless.service \
          vaultwarden.service \
          searx.service \
          stirling-pdf.service; do
          printf '  %-24s %s\n' "$unit" "$(unit_state "$unit")"
        done

        printf '\nloopback probes\n'
        probe nginx-healthz http://127.0.0.1/healthz
        probe zettel-health http://127.0.0.1:8083/api/health
        probe zettel-graph-json http://127.0.0.1:8083/graph.json
        probe mail-atlas http://127.0.0.1:8085/
        probe searx http://127.0.0.1:8888/
      '';
    })
  ];
}

{
  config,
  lib,
  pkgs,
  systemdJobs,
  ...
}: let
  cfg = config.services."immich-amazon-import";
  aphotos = pkgs.stdenvNoCC.mkDerivation {
    pname = "aphotos";
    version = "0.1.5";

    src = pkgs.fetchurl {
      url = "https://github.com/thedavidweng/amazon-photos/releases/download/v0.1.5/aphotos_0.1.5_linux_amd64.tar.gz";
      hash = "sha256-FTRopEYItKeBI3U6+WX3BlC1S3n8dupxF0PkB2W7wrY=";
    };

    nativeBuildInputs = [pkgs.autoPatchelfHook];
    buildInputs = [pkgs.stdenv.cc.cc.lib];

    unpackPhase = "tar -xzf $src";
    installPhase = ''
      install -Dm755 aphotos $out/bin/aphotos
    '';

    meta = {
      description = "Unofficial Amazon Photos CLI and SDK";
      homepage = "https://github.com/thedavidweng/amazon-photos";
      license = pkgs.lib.licenses.mit;
      mainProgram = "aphotos";
      platforms = ["x86_64-linux"];
      sourceProvenance = [pkgs.lib.sourceTypes.binaryNativeCode];
    };
  };
  stateDir = "/var/lib/${cfg.stateDirectory}";

  syncScript = pkgs.writeShellScript "immich-amazon-import" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [aphotos pkgs.immich-go pkgs.jq pkgs.gawk pkgs.coreutils pkgs.findutils pkgs.gnused pkgs.gnugrep]}"

    cookies_file=${lib.escapeShellArg cfg.cookiesFile}
    api_key_file=${lib.escapeShellArg cfg.apiKeyFile}
    staging_dir=${lib.escapeShellArg cfg.stagingDir}
    state_dir=${lib.escapeShellArg stateDir}
    state_file="$state_dir/seen.txt"
    manifest_dir="$state_dir/manifest"
    page_size=${toString cfg.searchPageSize}
    batch_size=${toString cfg.batchSize}
    bandwidth_mbps=${toString cfg.bandwidthLimitMbps}
    budget_bytes=${toString cfg.maxBytesPerRun}

    if [ ! -s "$cookies_file" ]; then
      echo "immich-amazon-import: $cookies_file is missing or empty" >&2
      exit 2
    fi
    if [ ! -s "$api_key_file" ]; then
      echo "immich-amazon-import: $api_key_file is missing or empty" >&2
      exit 2
    fi

    export APHOTOS_COOKIES_FILE="$cookies_file"
    export APHOTOS_JSON=1
    ${lib.optionalString (cfg.region != "") ''export APHOTOS_REGION=${lib.escapeShellArg cfg.region}''}

    mkdir -p "$staging_dir" "$state_dir" "$manifest_dir"
    touch "$state_file"

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    run_start=$SECONDS

    # --quiet: the per-chunk progress was 100k+ journal lines/day; aphotos_fail speaks instead.
    aphotos_err="$work/aphotos.err"
    aphotos_fail() { # rc what json-file
      local rc=$1 what=$2 json=$3 detail lines
      # jq and awk must never kill the reporter itself: under set -euo pipefail
      # a missing or malformed envelope fails the pipeline, the assignment
      # carries the status, and the shell exits inside the one function that
      # exists to speak — quiet mode removed every other witness.
      detail=$(jq -c '.error // empty' "$json" 2>/dev/null | head -c 300) || true
      lines=$(awk 'END { print NR }' "$aphotos_err" 2>/dev/null) || true
      lines=''${lines:-0}
      printf 'immich-amazon-import: %s failed (exit %s)' "$what" "$rc" >&2
      case $rc in
        2) printf ' — authentication expired: refresh the sops aphotos-cookies secret' >&2 ;;
        8) printf ' — CONFIG_ERROR: check HOME and the cookies path' >&2 ;;
      esac
      printf '\n' >&2
      if [ -n "$detail" ]; then
        printf 'immich-amazon-import: aphotos error: %s\n' "$detail" >&2
      fi
      if [ "$lines" -gt 0 ]; then
        printf 'immich-amazon-import: last %s aphotos line(s):\n' "$((lines < 15 ? lines : 15))" >&2
        tail -n 15 "$aphotos_err" | sed 's/^/  /' >&2
      fi
    }

    current_year=$(date +%Y)
    years=()
    year=$current_year
    while [ "$year" -ge ${toString cfg.firstYear} ]; do
      years+=("$year")
      year=$((year - 1))
    done

    for year in "''${years[@]}"; do
      ids="$manifest_dir/$year.ids"
      offset_file="$manifest_dir/$year.offset"
      done_marker="$manifest_dir/$year.done"

      if [ -f "$done_marker" ] && [ "$year" -lt "$current_year" ]; then
        continue
      fi
      if [ "$year" -eq "$current_year" ]; then
        : > "$ids"
        echo 0 > "$offset_file"
        rm -f "$done_marker"
      fi

      offset=$(cat "$offset_file" 2>/dev/null || echo 0)
      while :; do
        ok=0
        for attempt in 1 2 3; do
          rc=0
          aphotos search --quiet --timeout 5m --year "$year" --limit "$page_size" --offset "$offset" --json \
            > "$work/page.json" 2> "$aphotos_err" || rc=$?
          if [ "$rc" -eq 0 ] || [ "$rc" -eq 5 ]; then
            ok=1
            break
          fi
          if [ "$rc" -eq 2 ] || [ "$rc" -eq 8 ]; then
            aphotos_fail "$rc" "search $year@$offset" "$work/page.json"
            exit "$rc"
          fi
          echo "immich-amazon-import: search $year@$offset exit $rc; retrying" >&2
          sleep $((attempt * 30))
        done
        if [ "$ok" -ne 1 ]; then
          echo "immich-amazon-import: year $year enumeration incomplete; resuming next run" >&2
          break
        fi

        count=$(jq -r '.data.items | length' "$work/page.json")
        total=$(jq -r '.data.totalCount // 0' "$work/page.json")
        jq -r '.data.items[]? | select(.kind == "FILE") | .id // empty' "$work/page.json" >> "$ids"
        offset=$((offset + count))
        echo "$offset" > "$offset_file"

        if [ "$count" -eq 0 ]; then
          break
        fi
        if [ "$offset" -ge "$total" ]; then
          touch "$done_marker"
          break
        fi
        sleep 1
      done
    done

    : > "$work/all.ids"
    for year in "''${years[@]}"; do
      if [ -f "$manifest_dir/$year.ids" ]; then
        cat "$manifest_dir/$year.ids" >> "$work/all.ids"
      fi
    done
    awk '!seen[$0]++' "$work/all.ids" > "$work/manifest.ids"
    # An empty first file makes awk read the second as file one: 0 new forever.
    if [ -s "$state_file" ]; then
      awk 'NR == FNR { seen[$0] = 1; next } !seen[$0]' "$state_file" "$work/manifest.ids" > "$work/new.ids"
    else
      cp "$work/manifest.ids" "$work/new.ids"
    fi

    new_count=$(awk 'END { print NR }' "$work/new.ids")
    echo "immich-amazon-import: $new_count new media node(s), budget $budget_bytes bytes" >&2

    run_bytes=0
    if [ "$new_count" -gt 0 ]; then
      split -l "$batch_size" "$work/new.ids" "$work/batch."
      for batch in "$work"/batch.*; do
        [ -s "$batch" ] || continue
        key=$(sha1sum "$batch" | cut -c1-10)
        batch_dir="$staging_dir/b-$key"
        if [ ! -f "$batch_dir/.complete" ]; then
          rm -rf "$batch_dir"
          mkdir -p "$batch_dir"
        fi

        mapfile -t node_ids < "$batch"
        rc=0
        aphotos download \
          --quiet \
          --timeout 1h \
          --out "$batch_dir" \
          --on-conflict rename \
          --continue-on-error \
          --json \
          -- "''${node_ids[@]}" > "$work/download.json" 2> "$aphotos_err" || rc=$?

        if [ "$rc" -eq 2 ] || [ "$rc" -eq 8 ]; then
          aphotos_fail "$rc" "download batch $key" "$work/download.json"
          exit "$rc"
        fi
        if [ "$rc" -ne 0 ] && [ "$rc" -ne 5 ] && [ "$rc" -ne 3 ]; then
          aphotos_fail "$rc" "download batch $key" "$work/download.json"
          exit "$rc"
        fi

        jq -r '.data.items[]? | select(.status == "confirmed" or .status == "skipped") | .nodeId // empty' \
          "$work/download.json" >> "$state_file"
        sort -u -o "$state_file" "$state_file"
        failed=$(jq -r '.data.failed // 0' "$work/download.json")
        if [ "$failed" -eq 0 ]; then
          touch "$batch_dir/.complete"
        else
          echo "immich-amazon-import: $failed download(s) failed in this batch" >&2
        fi

        batch_bytes=$(du -sb "$batch_dir" | cut -f1)
        run_bytes=$((run_bytes + batch_bytes))
        echo "immich-amazon-import: batch $key done, $run_bytes/$budget_bytes bytes" >&2

        if [ "$bandwidth_mbps" -gt 0 ]; then
          target=$((run_bytes / (bandwidth_mbps * 125000)))
          elapsed=$((SECONDS - run_start))
          if [ "$target" -gt "$elapsed" ]; then
            sleep $((target - elapsed))
          fi
        fi

        if [ "$run_bytes" -ge "$budget_bytes" ]; then
          echo "immich-amazon-import: run budget reached; resuming next run" >&2
          break
        fi
      done
    fi

    echo "immich-amazon-import: run done, $new_count new node(s), $run_bytes bytes staged this run" >&2

    rc=0
    immich-go upload from-folder \
      --server ${lib.escapeShellArg cfg.immichUrl} \
      --api-key "$(cat "$api_key_file")" \
      --no-ui \
      --on-errors continue \
      --concurrent-tasks ${toString cfg.concurrentTasks} \
      --pause-immich-jobs=${
      if cfg.pauseJobs
      then "true"
      else "false"
    } \
      --log-level WARN \
      "$staging_dir" || rc=$?

    if [ "$rc" -ne 0 ]; then
      echo "immich-amazon-import: immich-go upload exit $rc; staging kept for the next run" >&2
      exit "$rc"
    fi

    ${lib.optionalString cfg.releaseUploadedBatches ''
      released=$(du -sb "$staging_dir" | cut -f1)
      find "$staging_dir" -mindepth 1 -maxdepth 1 -type d -name 'b-*' -print0 \
        | xargs -0r rm -rf --
      echo "immich-amazon-import: released $released staged byte(s) after a clean upload" >&2
    ''}
  '';

  job = systemdJobs.mkTimerJob {Type = "oneshot";} {
    description = "Back up Amazon Photos into Immich";
    timerDescription = "Frequent Amazon Photos to Immich backup";
    onCalendar = cfg.schedule;
    randomizedDelaySec = cfg.randomizedDelaySec;
    restartIfChanged = false;
    after = ["network-online.target" "immich-server.service"];
    wants = ["network-online.target"];
    requires = ["immich-server.service"];
    unitConfig.RequiresMountsFor = cfg.stagingDir;
    serviceConfig = {
      User = cfg.user;
      Group = cfg.group;
      StateDirectory = cfg.stateDirectory;
      StateDirectoryMode = "0700";
      ExecStart = "${syncScript}";
      # ProtectHome hides ~/.config/aphotos/config.yaml (CONFIG_ERROR, exit 8).
      Environment = "HOME=${stateDir}";
      TimeoutStartSec = "12h";
      UMask = "0027";
      Nice = 10;
      IOSchedulingClass = "idle";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ReadWritePaths = [cfg.stagingDir stateDir];
      NoNewPrivileges = true;
      RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
    };
  };
in {
  options.services."immich-amazon-import" = {
    enable = lib.mkEnableOption "the Amazon Photos to Immich import";

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "hourly";
      description = "systemd OnCalendar expression for the import.";
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = "Randomized delay added to the timer, so it does not start on the exact second.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "devji";
      description = "User that runs the transfer and owns the staging tree.";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "users";
      description = "Group of the transfer user.";
    };

    stagingDir = lib.mkOption {
      type = lib.types.path;
      default = "/srv/data/media/amazon-photos";
      description = "Local mirror of downloaded originals; immich-go uploads this tree.";
    };

    stateDirectory = lib.mkOption {
      type = lib.types.str;
      default = "immich-amazon-import";
      description = "systemd StateDirectory holding the search manifest and downloaded node IDs.";
    };

    immichUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:2283";
      description = "Immich server URL reachable from this host.";
    };

    cookiesFile = lib.mkOption {
      type = lib.types.path;
      default = "/run/secrets/aphotos-cookies";
      description = "File holding Amazon Photos session cookies (raw Cookie header, JSON, or Netscape cookies.txt).";
    };

    apiKeyFile = lib.mkOption {
      type = lib.types.path;
      default = "/run/secrets/immich-api-key";
      description = "File holding an Immich API key with upload (and job-control, when pauseJobs is on) permission.";
    };

    region = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Amazon marketplace region (us, ca, uk, jp, de, ...). Empty infers it from the cookie names.";
    };

    firstYear = lib.mkOption {
      type = lib.types.int;
      default = 1990;
      description = "Oldest capture year included in the manifest.";
    };

    searchPageSize = lib.mkOption {
      type = lib.types.int;
      default = 200;
      description = "Rows requested per search page (1-200); larger pages mean fewer throttled requests.";
    };

    batchSize = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Node IDs passed to one aphotos download invocation.";
    };

    bandwidthLimitMbps = lib.mkOption {
      type = lib.types.int;
      default = 20;
      description = "Average download rate kept by sleeping between batches; 0 disables pacing.";
    };

    maxBytesPerRun = lib.mkOption {
      type = lib.types.int;
      default = 50 * 1000 * 1000 * 1000;
      description = "Stop downloading after this many bytes in one run; the next run resumes.";
    };

    concurrentTasks = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Parallel immich-go upload tasks.";
    };

    pauseJobs = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Ask Immich to pause background jobs during the upload (needs an admin API key).";
    };

    releaseUploadedBatches = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Delete the `b-*` batch directories after immich-go reports a clean upload.
        The staged originals are then exactly the Immich assets, and the node-id
        manifest in the state directory is the re-download record.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${cfg.stagingDir} 0750 ${cfg.user} ${cfg.group} -"
    ];

    systemd.services.immich-amazon-import = job.service;
    systemd.timers.immich-amazon-import = job.timer;

    environment.systemPackages = [aphotos];
  };
}

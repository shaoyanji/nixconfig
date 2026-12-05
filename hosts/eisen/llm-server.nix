# eisen — offline MoE LLM inference (native llama.cpp, Vulkan/radv).
# Stack design and the trap ledger: docs/eisen-llm-architecture.md; note eisen-llm-stack.
{
  self,
  config,
  lib,
  pkgs,
  ...
}: let
  port = 8085; # Strata
  modelDir = "/mnt/storage/models";

  # SSE proxy policy, defined once: three vhosts (the model API, /eisen/ and
  # /router/) forwarded to this stack and each carried its own copy of it.
  # Streaming must not be buffered, and a cold model load outlives nginx's
  # 60 s default by far.
  sseProxy = ''
    proxy_buffering off;
    proxy_cache off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    client_max_body_size 0;
  '';

  tc = config.services.tailscale.package;

  # Trap: note eisen-llm-stack — After=tailscaled is ordering, not readiness;
  # wait for BackendState=Running or the unit dies "unexpected state: NoState".
  waitForTailscale = pkgs.writeShellScript "wait-for-tailscale-running" ''
    set -eu
    for _ in $(seq 1 60); do
      if ${lib.getExe tc} status --json 2>/dev/null \
        | ${lib.getExe pkgs.jq} -e '.BackendState == "Running"' >/dev/null 2>&1; then
        exit 0
      fi
      sleep 2
    done
    echo "tailscaled backend not Running after 120s" >&2
    exit 1
  '';

  # A Steam game is recognised by a process whose executable lives under a
  # Steam library's steamapps/common/. See the unit below for why gamescope
  # and gamescopereaper cannot be used as "is a game running" signals here.
  gamingGuard = pkgs.writeShellScript "llama-swap-gaming-guard" ''
    set -eu
    # /run, so the marker dies at boot: services start from their own units then,
    # and there is nothing to resume.
    state=/run/llama-swap-gaming-guard.yielded

    gaming() {
      local p t
      for p in /proc/[0-9]*/exe; do
        t=$(readlink "$p" 2>/dev/null) || continue
        case "$t" in
          */steamapps/common/*) return 0 ;;
        esac
      done
      return 1
    }

    busy() {
      systemctl is-active --quiet strata.service \
        || systemctl is-active --quiet llama-swap.service \
        || systemctl is-active --quiet eisen-qwen4.service
    }

    while true; do
      if gaming; then
        touch "$state"
        # Raises the marker on every pass, not just when the game is first seen:
        # anything that brings the engine back mid-game (a hand `systemctl start`,
        # a switch activating a changed unit) is stopped again here, so the card
        # stays the game's for as long as it runs.
        if busy; then
          echo "game detected - yielding, stopping llama-swap, strata, and eisen-qwen4"
          systemctl stop llama-swap.service strata.service eisen-qwen4.service || true
        fi
      elif [ -e "$state" ]; then
        echo "game exited - resuming llama-swap, strata, and eisen-qwen4"
        # Separate starts: llama-swap is dormant and its unit does not exist, and
        # one failing start must not skip strata.
        systemctl start strata.service || true
        systemctl start llama-swap.service || true
        systemctl start eisen-qwen4.service || true
        rm -f "$state"
      fi
      # 5 s, not 15: a game that starts while the engine holds 6.1 GiB of 8.18 GiB
      # VRAM has the allocator's full attention for the first seconds.
      sleep 5
    done
  '';

  qwenName = "Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf";
  qwenFile = "${modelDir}/${qwenName}";
  qwenUrl = "https://huggingface.co/bartowski/Qwen_Qwen3.6-35B-A3B-GGUF/resolve/main/${qwenName}";

  qwen4Port = 8086;
  qwen4Dir = "${modelDir}/qwen4-35b-a3b-ud-iq2-xs";
  qwen4Shard1 = "${qwen4Dir}/Qwen4-35B-A3B-UD-IQ2_XS-00001-of-00002.gguf";
  qwen4Shard2 = "${qwen4Dir}/Qwen4-35B-A3B-UD-IQ2_XS-00002-of-00002.gguf";
  qwen4Url1 = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ2_XS/Qwen4-35B-A3B-UD-IQ2_XS-00001-of-00002.gguf";
  qwen4Url2 = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ2_XS/Qwen4-35B-A3B-UD-IQ2_XS-00002-of-00002.gguf";
  llamaVulkan = pkgs.llama-cpp.override {vulkanSupport = true;};

  # Dormant: note eisen-llm-stack; fork block below.
  /*
  kolibriName = "Kolibri-1-Q4_K_M.gguf";
  kolibriFile = "${modelDir}/${kolibriName}";
  kolibriUrl = "https://huggingface.co/Hob-forge/Kolibri-1-GGUF/resolve/main/${kolibriName}";

  bonsaiName = "Ternary-Bonsai-2-27B-PTQ1_0.gguf";
  bonsaiFile = "${modelDir}/${bonsaiName}";
  bonsaiUrl = "https://huggingface.co/prism-ml/Ternary-Bonsai-2-27B-gguf/resolve/main/${bonsaiName}";
  */

  # Dormant: note eisen-llm-stack (energy-cost retirement, 2026-10-19). Revive
  # by uncommenting this block plus the matching vars, fetch unit and model entry.
  /*
  # Vulkan (radv) build pinned to 0.7.0 (release v0.7.0 / build 11669 / commit 620d222).
  # RX 5700 (Navi 10) uses the Vulkan backend; dynamic CPU dispatch provides AVX2 for Haswell-EP.
  # The web UI is disabled in CMake to eliminate Node.js/npm dependencies during headless server builds.
  llama = (pkgs.llama-cpp.override {vulkanSupport = true;}).overrideAttrs (old: rec {
    version = "0.7.0";
    src = pkgs.fetchFromGitHub {
      owner = "ggml-org";
      repo = "llama.cpp";
      tag = "v${version}";
      hash = "sha256-pEDYgI3AMTU+cekvRX7NNt5wddznydQSNuerswvEpsA=";
    };
    npmDeps = null;
    npmDepsHash = null;
    preConfigure = "";
    nativeBuildInputs = lib.filter (p: p != pkgs.nodejs_latest && p != pkgs.npmHooks.npmConfigHook) old.nativeBuildInputs;
    cmakeFlags =
      (lib.filter (flag: !(lib.hasPrefix "-DLLAMA_BUILD_NUMBER=" flag || lib.hasPrefix "-DLLAMA_BUILD_COMMIT=" flag)) old.cmakeFlags)
      ++ [
        "-DLLAMA_BUILD_NUMBER=11669"
        "-DLLAMA_BUILD_COMMIT=620d222"
        "-DLLAMA_BUILD_UI=OFF"
        "-DLLAMA_USE_PREBUILT_UI=OFF"
      ];
  });

  # PrismML fork of llama.cpp, pinned to the #238 merge commit (3ae4f51,
  # 2026-09-21) — the merge the PrismML known-issues page ties to the
  # Vulkan ternary fixes. Serves Bonsai only; Qwen/Kolibri stay on `llama` above. Same
  # override pattern (Vulkan, no web-UI npm step), plus
  # -DLLAMA_BUILD_TESTS=OFF (community-reported mandatory for this fork).
  llamaPrism = (pkgs.llama-cpp.override {vulkanSupport = true;}).overrideAttrs (old: rec {
    version = "prism-3ae4f51";
    src = pkgs.fetchFromGitHub {
      owner = "PrismML-Eng";
      repo = "llama.cpp";
      rev = "3ae4f51087d8d9292eda16ee00cec54e798ea576";
      hash = "sha256-oS04cLZ8Zft5HIOyGO9zVCsGs7g67c+i1a2rDVtRfaY=";
    };
    npmDeps = null;
    npmDepsHash = null;
    preConfigure = "";
    nativeBuildInputs = lib.filter (p: p != pkgs.nodejs_latest && p != pkgs.npmHooks.npmConfigHook) old.nativeBuildInputs;
    cmakeFlags =
      (lib.filter (flag: !(lib.hasPrefix "-DLLAMA_BUILD_NUMBER=" flag || lib.hasPrefix "-DLLAMA_BUILD_COMMIT=" flag)) old.cmakeFlags)
      ++ [
        "-DLLAMA_BUILD_COMMIT=3ae4f51"
        "-DLLAMA_BUILD_UI=OFF"
        "-DLLAMA_USE_PREBUILT_UI=OFF"
        "-DGGML_VULKAN=ON"
        "-DLLAMA_BUILD_TESTS=OFF"
      ];
  });

  # Kolibri-1: Aleph-Alpha Kolibri-1 arch support via the Hob-forge patch
  # (kolibri1-llama.cpp.patch, 4-patch series by Seraphiel102, 2026-10-03:
  # SIGMOID_LOGIT_ADD expert gating + kolibri1 arch registration + model
  # impl + converter bits) against upstream commit 836d571 (2026-10-03).
  # Stock llama.cpp lacks the `kolibri1` architecture and exits with
  # "unknown model architecture: 'kolibri1'". Serves Kolibri only. Same
  # override pattern (Vulkan, no web-UI npm step). The patch also touches
  # conversion/ + gguf-py/ (converter, not compiled) and
  # tests/test-llama-archs.cpp.
  # Home: docs/eisen-llm-architecture.md §"Kolibri-1 needs a patched llama.cpp".
  llamaKolibri = (pkgs.llama-cpp.override {vulkanSupport = true;}).overrideAttrs (old: rec {
    version = "kolibri-836d571";
    src = pkgs.fetchFromGitHub {
      owner = "ggml-org";
      repo = "llama.cpp";
      rev = "836d57176dc699a726c55418e4f96b8ca628e1bf";
      hash = "sha256-JhlwSNvYpG/HGzc+YXjy1pEC1t2iL2K2gR0Uhtoa7Do=";
    };
    patches = [
      (pkgs.fetchpatch {
        url = "https://huggingface.co/Hob-forge/Kolibri-1-GGUF/resolve/main/kolibri1-llama.cpp.patch";
        hash = "sha256-65Swaq5XYxpnXbsNYk4sPcVtOBchDx87miwucWBKQrA=";
      })
    ];
    npmDeps = null;
    npmDepsHash = null;
    preConfigure = "";
    nativeBuildInputs = lib.filter (p: p != pkgs.nodejs_latest && p != pkgs.npmHooks.npmConfigHook) old.nativeBuildInputs;
    cmakeFlags =
      (lib.filter (flag: !(lib.hasPrefix "-DLLAMA_BUILD_NUMBER=" flag || lib.hasPrefix "-DLLAMA_BUILD_COMMIT=" flag)) old.cmakeFlags)
      ++ [
        "-DLLAMA_BUILD_COMMIT=836d571"
        "-DLLAMA_BUILD_UI=OFF"
        "-DLLAMA_USE_PREBUILT_UI=OFF"
        "-DGGML_VULKAN=ON"
      ];
  });
  */

  /*
  # Stock nixpkgs llama.cpp with Vulkan (radv NAVI10): Hydra builds this
  # variant, so it substitutes instead of compiling on eisen.
  llama = pkgs.llama-cpp.override {vulkanSupport = true;};
  */
  # DFlash2 speculative-decoding head for Qwen: a block-diffusion drafter
  # trained for this exact target (vocab 248320, matching) that is verified by
  # the target, so output distribution is unchanged. Measured on eisen on a
  # 256-token generation: 13.5 -> 19.0 tok/s (+40%), 48% draft acceptance, head
  # fully resident in VRAM. Kolibri-1 has no equivalent head, and borrowing one
  # is impossible — Qwen3's 152k vocab does not match Qwen3.6's 248k, so a
  # cross-family draft fails to load. n-gram speculation (`--spec-type
  # ngram-*`) was also measured here and is a wash (12.5–13.8 tok/s), i.e. no
  # self-repetition to exploit on this workload.
  # Home: docs/eisen-llm-architecture.md §"Speculative decoding (Qwen only, measured)".
  dflashName = "Qwen3.6-35B-A3B-DFlash2-Q8_0.gguf";
  dflashFile = "${modelDir}/${dflashName}";
  dflashUrl = "https://huggingface.co/aminya/Qwen3.6-35B-A3B-DFlash2-GGUF/resolve/main/${dflashName}";

  # Kev-4B GGUF — kept on disk for direct tests; never served, never routed.
  # Story: note eisen-llm-stack.
  kevFile = "${modelDir}/Kev-4B-Q8_0.gguf";
  kevUrl = "https://huggingface.co/ggml-org/Kev-4B-GGUF/resolve/main/Kev-4B-Q8_0.gguf";
  /*
  dflashFlags = "--spec-draft-model ${dflashFile} --spec-type draft-dflash --spec-draft-n-max 7 --spec-draft-ngl 99";

  # llama-swap substitutes ${PORT} with a free port before exec'ing the server.
  # --reasoning-format none preserves standard OpenAI delta.content streaming
  # and prevents stripping thinking tokens into null delta.content.
  # --parallel 1 dedicates the full context pool and RAM bandwidth to the active prompt.
  mkCmd = {
    model,
    alias,
    spec ? "",
    binary ? llama,
    ctxSize ? 32768,
    experts ? true,
    # CPU threads for generation. Default 12 = eisen's Xeon E5-2673 v3
    # physical cores; a MoE model that keeps its expert FFNs in DDR3-1600 is
    # memory-bandwidth bound, so hyperthreads help only up to the point the
    # two siblings contend for the same cache lines. Measured on Kolibri
    # 2026-10-19: tg128 9.17 t/s at 12 threads vs 8.42 at 24.
    threads ? 12,
    # Prompt/batch threads. SMT does help the batch path (pp256 47.41 t/s at
    # 12 vs 64.70 at 24 on the same run), so a model can split the two.
    # null leaves llama.cpp's default (same as `threads`).
    threadsBatch ? null,
  }:
    "${lib.getExe' binary "llama-server"} --host 127.0.0.1 --port \${PORT} "
    + "--model ${model} --alias ${alias} --threads ${toString threads} "
    + lib.optionalString (threadsBatch != null) "--threads-batch ${toString threadsBatch} "
    + "--parallel 1 --ctx-size ${toString ctxSize} "
    + "--flash-attn on --jinja --metrics --reasoning-format none --n-gpu-layers 99 "
    + (lib.optionalString experts "--override-tensor exps=CPU ")
    + "--cache-type-k q8_0 --cache-type-v q8_0 "
    + spec;
  */

  # Re-test recipe: docs/eisen-llm-architecture.md §"Kolibri-1 needs a patched
  # llama.cpp" (stock binary exits "unknown model architecture: 'kolibri1'").

  # Idempotent, resumable weight fetch — runs only when the GGUF is absent.
  mkFetch = import ../../modules/config/fetch-unit.nix {inherit pkgs lib;};
in {
  imports = [
    self.modules."profiles.nixbuild-client"
  ];

  # Remote builder client for nixbuild.net (distributed builds).
  profiles.nixbuild-client.enable = true;

  # Model weight repository on the persistent storage array.
  systemd.tmpfiles.rules = [
    "d ${modelDir} 0755 devji users - -"
    "d ${qwen4Dir} 0755 devji users - -"
  ];

  systemd.services."eisen-llm-qwen" = mkFetch {
    file = qwenFile;
    url = qwenUrl;
  };
  systemd.services."eisen-llm-qwen4-shard1" = mkFetch {
    file = qwen4Shard1;
    url = qwen4Url1;
  };
  systemd.services."eisen-llm-qwen4-shard2" = mkFetch {
    file = qwen4Shard2;
    url = qwen4Url2;
  };

  systemd.services."eisen-qwen4" = {
    description = "Unsloth Qwen4-35B-A3B UD-IQ2_XS (2-bit MoE + SSD Engram) on RX 5700 XT Vulkan";
    after = [
      "network-online.target"
      "mnt-storage.mount"
      "eisen-llm-qwen4-shard1.service"
      "eisen-llm-qwen4-shard2.service"
    ];
    wants = [
      "eisen-llm-qwen4-shard1.service"
      "eisen-llm-qwen4-shard2.service"
    ];
    unitConfig = {
      ConditionPathExists = [
        "/dev/dri/renderD128"
        qwen4Shard1
        qwen4Shard2
      ];
      StartLimitBurst = 3;
      StartLimitIntervalSec = 300;
    };
    environment = {
      GGML_VK_VISIBLE_DEVICES = "0";
      RADV_PERFTEST = "gpl";
    };
    serviceConfig = {
      Type = "simple";
      User = "devji";
      Group = "users";
      SupplementaryGroups = ["video" "render"];
      ExecStart = lib.concatStringsSep " " [
        (lib.getExe' llamaVulkan "llama-server")
        "--host 127.0.0.1"
        "--port ${toString qwen4Port}"
        "--model ${qwen4Shard1}"
        "--alias qwen4-35b-a3b-2bit"
        "--threads 12"
        "--threads-batch 24"
        "--parallel 1"
        "--ctx-size 32768"
        "--flash-attn on"
        "--jinja"
        "--metrics"
        "--reasoning-format none"
        "--n-gpu-layers 99"
        "--override-tensor exps=CPU"
        "--cache-type-k q8_0"
        "--cache-type-v q8_0"
      ];
      Restart = "on-failure";
      RestartSec = 10;
    };
  };
  # Dormant: note eisen-llm-stack.
  /*
  systemd.services."eisen-llm-kolibri" = mkFetch {
    file = kolibriFile;
    url = kolibriUrl;
  };
  systemd.services."eisen-llm-bonsai" = mkFetch {
    file = bonsaiFile;
    url = bonsaiUrl;
  };
  */
  systemd.services."eisen-llm-kev" = mkFetch {
    file = kevFile;
    url = kevUrl;
  };

  systemd.services."eisen-llm-dflash" = mkFetch {
    file = dflashFile;
    url = dflashUrl;
  };

  # --- Native llama.cpp servers, swapped on demand (no Ollama) ---
  # Dormant: note eisen-llm-stack — revive by uncommenting this block and
  # setting port back to 8080.
  /*
  # Weights and the storage mount must exist before llama-swap accepts traffic.
  systemd.services.llama-swap = {
    after = [
      "eisen-llm-qwen.service"
      "eisen-llm-dflash.service"
      "mnt-storage.mount"
    ];
    wants = [
      "eisen-llm-qwen.service"
      "eisen-llm-dflash.service"
    ];
  };

  services.llama-swap = {
    enable = true;
    listenAddress = "0.0.0.0";
    inherit port;
    settings = {
      healthCheckTimeout = 600;
      # Unload an idle model so the next swap has the RAM to load the other.
      ttl = 900;
      models = {
        "qwen3.6-35b-a3b" = {
          cmd = mkCmd {
            model = qwenFile;
            alias = "qwen3.6-35b-a3b";
            spec = dflashFlags;
          };
          aliases = ["qwen"];
        };
      };
    };
  };
  */

  # --- Auto-yield to gaming ------------------------------------------------
  #
  # eisen is a gaming desktop first. Gamescope and gamescopereaper are ALWAYS
  # running here (the Steam tenfoot kiosk session), so neither is a usable
  # "is a game running" signal — using them would suspend the LLM permanently.
  # The reliable signal is a process whose executable lives under a Steam
  # library's steamapps/common/, which covers native, Proton and
  # SteamLinuxRuntime-container games alike, and leaves the LLM alone when
  # only Steam itself is idle in the background.
  #
  # On detection both services are stopped outright rather than left holding a
  # half-starved model (and re-stopped if they come back while the game runs): Strata frees its resident expert arena plus the 6.1 GiB
  # of 8.18 GiB VRAM it holds (hosts/eisen/MANUAL.md §7), and the API answers
  # connection-refused until the game exits — an honest "yielded to gaming"
  # instead of a model quietly competing for VRAM. `llama-swap.service` is
  # dormant (llm-server.nix): the stop/start is a no-op there, kept so reviving
  # the llama-swap block restores the same guard behaviour.
  systemd.services."llama-swap-gaming-guard" = {
    description = "Suspend the LLM while a Steam game is running";
    after = ["llama-swap.service"];
    wantedBy = ["multi-user.target"];
    path = [config.systemd.package pkgs.coreutils];
    serviceConfig = {
      ExecStart = gamingGuard;
      Restart = "always";
      RestartSec = 10;
    };
  };

  # --- LAN: plain http://eisen.lan/v1 (nginx :80 -> Strata :8085) ---
  services.nginx = {
    enable = true;
    recommendedProxySettings = true;
    virtualHosts."eisen.lan" = {
      # Fact: inventory.toml — eisen.lan is a DHCP alias; the name is durable.
      serverAliases = ["eisen" "192.168.3.91"];
      listen = [
        {
          addr = "0.0.0.0";
          port = 80;
        }
      ];
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString port}";
        proxyWebsockets = false;
        extraConfig = sseProxy;
      };
    };
  };

  # --- Router: http://eisen.lan/router/* -> 127.0.0.1:8000 ----------------
  # Exposes the decision router on :80 (loopback-only otherwise) so LAN
  # clients can reach it. The /router/ prefix is stripped by the trailing
  # slash, so the router sees /v1/chat/completions + /v1/decisions.
  # Same pattern as parakeet /stt/.
  services.nginx.virtualHosts."eisen.lan".locations."/router/" = {
    proxyPass = "http://127.0.0.1:${toString config.services.llm-decision-router.port}/";
    proxyWebsockets = false;
    extraConfig = ''
      proxy_buffering off;
      proxy_cache off;
      # A generation can run to the router's 110s cap + cold-load queueing.
      proxy_read_timeout 3600s;
      proxy_send_timeout 3600s;
      client_max_body_size 0;
    '';
  };

  # The primary tailnet exposure. Why: .agents/deploy/hosts/eisen.md §"Exposure".
  systemd.services."tailscale-serve-node" = {
    description = "Serve eisen's LLM API on the node's tailnet HTTPS name";
    after = [
      "tailscaled.service"
      "tailscaled-autoconnect.service"
    ];
    wants = ["tailscaled.service"];
    wantedBy = ["multi-user.target"];
    partOf = ["tailscaled.service"];
    unitConfig = {
      StartLimitIntervalSec = 300;
      StartLimitBurst = 30;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStartPre = waitForTailscale;
      ExecStart = "${lib.getExe tc} serve --bg http://127.0.0.1:${toString port}";
    };
  };

  # Alias form: https://eisen-llm.<tailnet>.ts.net/v1 . This is nixpkgs' own
  # declarative path, but `svc:` names only resolve once the tailnet's
  # "Services" preview is enabled in the admin console; until then it is inert
  # but harmless, so it stays declared alongside the node serve above.
  services.tailscale.serve = {
    enable = true;
    services.eisen-llm = {
      endpoints."tcp:443" = "http://127.0.0.1:${toString port}";
    };
  };

  # Trap: note eisen-llm-stack — `tailscale-serve` is ordered After=tailscaled
  # but raced its backend at boot and died once with no retry (2026-10-19).
  systemd.services.tailscale-serve = {
    serviceConfig = {
      TimeoutStartSec = 150;
      ExecStartPre = lib.mkBefore [
        (pkgs.writeShellScript "tailscale-serve-wait" ''
          set -euo pipefail
          state=NoState
          for _ in $(seq 1 60); do
            state=$(${tc}/bin/tailscale status --json 2>/dev/null | ${pkgs.jq}/bin/jq -r '.BackendState // "NoState"' 2>/dev/null || echo NoState)
            if [ "$state" = Running ]; then
              exit 0
            fi
            sleep 2
          done
          echo "tailscale-serve: tailscaled not Running after 120s (last: $state)" >&2
          exit 1
        '')
      ];
    };
  };

  # Expose on the LAN + tailnet only (llama workload).
  networking.firewall.allowedTCPPorts = [80 port];
}

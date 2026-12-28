# lib/agent-cascade.nix — the agy -> freebuff -> hermes fallback, as shell text.
# Used by hosts/frieren/infra-stack.nix and hosts/delphi/infra-stack.nix; each
# reads only its own ~/.hermes/.env and rendered hermes.env, so no credential
# crosses hosts. Tier 4 (Crush) was retired 2026-11-06: no free credits left.
{
  pkgs,
  home,
  tier1Model,
  # frieren loads the env files before Tier 1 (the fallback tiers read keys from
  # them); delphi loads none until Tier 3, because its Tier 1 is the OAuth route.
  loadEnvBeforeTier1 ? false,
}: let
  loadEnv = ''
    for hermes_env in "${home}/.hermes/.env" "${home}/.config/hermes/hermes.env"; do
      if [ -f "$hermes_env" ]; then
        set -a
        # shellcheck disable=SC1090
        source "$hermes_env" 2>/dev/null || true
        set +a
      fi
    done
  '';
in ''
  run_agent_cascade() {
    local prompt="$1" hermes_env
    ${
    if loadEnvBeforeTier1
    then loadEnv
    else ""
  }
    echo "=== [$(date)] Agent Cascade: Attempting Tier 1 (agy / ${tier1Model}) ==="
    if ${pkgs.antigravity-cli}/bin/agy --model "''${GEMINI_MODEL:-${tier1Model}}" --output-format json --dangerously-skip-permissions -p "$prompt"; then
      echo "=== [$(date)] Agent Cascade: Tier 1 (agy) succeeded. ==="
      return 0
    fi
    echo "=== [$(date)] WARN: agy failed (credit exhaustion, quota, or execution error). Attempting fallback... ===" >&2

    if command -v freebuff-headless >/dev/null 2>&1 || [ -x "${home}/.local/bin/freebuff-headless" ]; then
      echo "=== [$(date)] Agent Cascade: Attempting Tier 2 (freebuff-headless) ==="
      local fb_bin
      fb_bin="$(command -v freebuff-headless 2>/dev/null || echo "${home}/.local/bin/freebuff-headless")"
      if "$fb_bin" -C "${home}" -t 600 "$prompt"; then
        echo "=== [$(date)] Agent Cascade: Tier 2 (freebuff-headless) succeeded. ==="
        return 0
      fi
      echo "=== [$(date)] WARN: freebuff-headless failed. Attempting Tier 3 fallback... ===" >&2
    fi

    # `-q`/`--oneshot` belong to `hermes chat`; top-level `hermes -q` exits 2 on argparse.
    if command -v hermes >/dev/null 2>&1 || [ -x "/run/current-system/sw/bin/hermes" ]; then
      echo "=== [$(date)] Agent Cascade: Attempting Tier 3 (hermes) ==="
      local hermes_bin
      hermes_bin="$(command -v hermes 2>/dev/null || echo "/run/current-system/sw/bin/hermes")"
      ${
    if loadEnvBeforeTier1
    then ""
    else loadEnv
  }
      if "$hermes_bin" chat -q "$prompt" --oneshot -Q --run-budget 600; then
        echo "=== [$(date)] Agent Cascade: Tier 3 (hermes) succeeded. ==="
        return 0
      fi
      echo "=== [$(date)] WARN: hermes failed. ===" >&2
    fi

    echo "=== [$(date)] ERROR: All agent execution tiers in cascade failed. ===" >&2
    return 1
  }
''

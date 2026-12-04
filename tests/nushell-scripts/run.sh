#!/usr/bin/env bash
# Regression test for custom Nushell modules under modules/config/.
# Proves:
#   1. Every tracked .nu file parses and sources cleanly under nu.
#   2. Combined sourcing preserves pre-existing hooks/completers (merge deep).
#   3. secrets.nu loads tmpfs cache, exposes status/list/get/clear, and is immune to `alias ls = eza`.
#   4. jobby.nu reads canonical nixconfig lib/matt/{resume,lebenslauf}.json and is immune to `alias ls = eza`.
#   5. utils/todoist/mataroa fail with actionable errors when secrets are absent and parse URLs cleanly.
#
# Never runs `nix build` (gate discipline); uses $NU, PATH `nu`, or skips if unavailable.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

nu_bin="${NU:-}"
if [ -z "$nu_bin" ]; then
  if command -v nu >/dev/null 2>&1; then
    nu_bin="$(command -v nu)"
  else
    echo "skip nushell-scripts: nu not on PATH (pass NU=/path/to/nu to run)"
    exit 0
  fi
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# 1. Individual parse/source checks
for f in "$repo"/modules/config/secrets.nu "$repo"/modules/config/nu/*.nu; do
  "$nu_bin" --no-config-file -c "source $f"
done
echo "ok   all tracked .nu modules parse and source cleanly"

# 2. Combined load + merge deep hook/completer preservation + nutasks descriptions
"$nu_bin" --no-config-file -c "
  use std/assert
  \$env.config = {
    hooks: { command_not_found: [{|cmd| \$\"cnf:(\$cmd)\"}] }
    completions: { external: { completer: {|spans| [\"fake\"] } } }
  }
  source $repo/modules/config/secrets.nu
  source $repo/modules/config/nu/config.nu
  source $repo/modules/config/nu/llm.nu
  source $repo/modules/config/nu/decision.nu
  source $repo/modules/config/nu/mataroa.nu
  source $repo/modules/config/nu/utils.nu
  source $repo/modules/config/nu/finance.nu
  source $repo/modules/config/nu/de.nu
  source $repo/modules/config/nu/jobby.nu
  source $repo/modules/config/nu/todoist.nu
  source $repo/modules/config/nu/dispatch.nu

  assert (\$env.config.edit_mode == \"vi\")
  assert (\$env.config.show_banner == false)
  assert ((do (\$env.config.hooks.command_not_found | first) \"foo\") == \"cnf:foo\")
  assert ((do \$env.config.completions.external.completer [\"git\"]) == [\"fake\"])
  let tasks = (nutasks)
  assert ((\$tasks | length) > 100)
  assert ((\$tasks | where task == \"jobby:resume:show\" | length) == 1)
  assert ((\$tasks | where task == \"secrets:status\" | length) == 1)
"
echo "ok   combined load preserves hooks/completer and exposes nutasks"

# 3. secrets.nu runtime with `alias ls = eza` active
printf '{"GROQ_API_KEY":"gsk_test_123","TODOIST_API_TOKEN":"tok_test_456"}\n' > "$tmp/nushell-secrets.json"
chmod 600 "$tmp/nushell-secrets.json"
XDG_RUNTIME_DIR="$tmp" NIXCONFIG_DIR="$repo" "$nu_bin" --no-config-file -c "
  use std/assert
  alias ls = echo \"NOT_A_TABLE\"
  source $repo/modules/config/secrets.nu
  let st = (secrets status)
  assert (\$st.cache_exists == true)
  assert (\$st.loaded >= 2)
  assert ((secrets get GROQ_API_KEY) == \"gsk_test_123\")
  let lst = (secrets list)
  assert ((\$lst | where name == \"GROQ_API_KEY\" | get 0.set) == true)
  let missing_err = (try { secrets get DOES_NOT_EXIST; \"no-err\" } catch {|e| \$e.msg })
  assert (\$missing_err | str contains \"is not set\")
  secrets clear
  assert (not (\$st.cache_file | path exists))
  assert (\$env.GROQ_API_KEY? == null)
  assert (\$env.TODOIST_API_TOKEN? == null)
"
echo "ok   secrets.nu cache/status/list/get/clear pass with ls alias"

# 4. jobby.nu runtime with `alias ls = eza` active
mkdir -p "$tmp/jobby"
(
  cd "$tmp/jobby"
  NIXCONFIG_DIR="$repo" "$nu_bin" --no-config-file -c "
    use std/assert
    alias ls = echo \"NOT_A_TABLE\"
    source $repo/modules/config/nu/jobby.nu
    let basics = (jobby resume show --section basics)
    assert ((\$basics.name | str length) > 0)
    let de_cv = (jobby resume show --lang de)
    assert ((\$de_cv | columns | length) > 3)
    let imported = (jobby importjson)
    assert (\"resume.json\" | path exists)
    assert (\$imported.basics.name == \$basics.name)
  "
)
echo "ok   jobby.nu canonical resume show/importjson pass with ls alias"

# 5. Clean error messages, qrdecode url, and pancakes --max_iters 0 guard
# The guards below assert a key is ABSENT, so the caller's environment decides
# the verdict unless it is stripped: a pane that sourced ~/.hermes/.env (or any
# shell exporting these) turns the assertion into a live API call. Strip exactly
# the keys this section asserts absent, not the whole environment.
strip=()
for k in IMPROVMX_API_KEY IMPROVMX_DOMAIN TODOIST_API_TOKEN MATAROA_BEARER_TOKEN; do
  strip+=(-u "$k")
done
env "${strip[@]}" "$nu_bin" --no-config-file -c "
  use std/assert
  source $repo/modules/config/nu/utils.nu
  source $repo/modules/config/nu/todoist.nu
  source $repo/modules/config/nu/mataroa.nu
  source $repo/modules/config/nu/llm.nu
  let e1 = (try { improvmx get; \"no-err\" } catch {|e| \$e.msg })
  assert (\$e1 | str contains \"IMPROVMX_API_KEY is required\")
  let e2 = (try { todoist get; \"no-err\" } catch {|e| \$e.msg })
  assert (\$e2 | str contains \"TODOIST_API_TOKEN is not set\")
  let e3 = (try { mget; \"no-err\" } catch {|e| \$e.msg })
  assert (\$e3 | str contains \"MATAROA_BEARER_TOKEN is not set\")
  let e4 = (try { pancakes \"echo hi\" --max_iters 0; \"no-err\" } catch {|e| \$e.msg })
  assert (\$e4 | str contains \"--max_iters must be >= 1\")
  let parsed = (\"https://example.com/path?a=1\" | qrdecode url)
  assert (\$parsed.host == \"example.com\")
"
echo "ok   utils/todoist/mataroa/llm error guards and qrdecode url pass"

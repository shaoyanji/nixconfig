#!/usr/bin/env bash
# Regression fixture for `task checks:nushell:abi` — scripts/task/
# nushell-abi-check.sh compares nushell and plugin versions read out of the
# pinned nixpkgs. Drift cannot be seeded in the pin itself, so the fixture
# interposes a `nix` shim on PATH that answers the script's evals with a
# split pin: nushell ahead of polars. The unmodified script must refuse and
# name the drifted plugin; the eval-failure path must exit 2, not 1; with no
# shim the live pin must pass.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/nushell-abi-check.sh"
[ -x "$script" ] || { echo "fixture: $script missing or not executable" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

# The shim answers exactly the four eval shapes the script makes; anything
# else is a loud error so a script change cannot silently pass here.
write_shim() {
  local dir="$1" polar_version="$2"
  cat > "$dir/nix" <<SHIM
#!/usr/bin/env bash
case "\$*" in
  *nixpkgs#nushell.version*) echo 0.116.1 ;;
  *nushellPlugins.query.version*) echo 0.116.1 ;;
  *nushellPlugins.gstat.version*) echo 0.116.1 ;;
  *nushellPlugins.formats.version*) echo 0.116.1 ;;
  *nushellPlugins.polars.version*) echo $polar_version ;;
  *) echo "shim: unexpected eval: \$*" >&2; exit 42 ;;
esac
SHIM
  chmod +x "$dir/nix"
}

# Case 1: drifted pin — polars behind nushell. Exit 1, and the output names
# the drifted plugin so an operator knows which compat handling is owed.
mkdir -p "$tmp/drift"
write_shim "$tmp/drift" 0.115.0
out="$(PATH="$tmp/drift:$PATH" bash "$script" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'nushellPlugins.polars'; then
  echo "ok   drifted pin refused, polars named"
else
  echo "FAIL drift case: rc=$rc (want 1), output: $out" >&2
  fail=1
fi

# Case 2: split the other way — nushell behind would be the same class, so
# instead prove the evaluator-failure path: a shim that cannot answer exits
# the script 2, the cannot-decide code, never the drift code.
mkdir -p "$tmp/dead"
cat > "$tmp/dead/nix" <<'SHIM'
#!/usr/bin/env bash
exit 1
SHIM
chmod +x "$tmp/dead/nix"
PATH="$tmp/dead:$PATH" bash "$script" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   unevaluable pin exits 2, not the drift code"
else
  echo "FAIL dead-eval case: rc=$rc (want 2)" >&2
  fail=1
fi

# Case 3: the live pin passes with no shim at all.
out="$(bash "$script" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   live pin: $(printf '%s' "$out" | head -1)"
else
  echo "FAIL live pin: rc=$rc — real drift or a broken evaluator, investigate before trusting this fixture" >&2
  fail=1
fi

exit "$fail"

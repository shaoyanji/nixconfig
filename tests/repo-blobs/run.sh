#!/usr/bin/env bash
# Fixture for checks:repo:blobs — a scratch git repo, synthetic history, and
# MAX=1024 so the seed blobs are kilobytes, not half a megabyte.
#   1. an over-MAX blob in committed history → --history exits 1 naming it
#   2. the same blob staged but uncommitted  → --index exits 1 naming it
#   3. an over-MAX path inside ALLOW globs   → allowed, exit 0
#   4. the live tree                          → --history names only the shipped plates
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null || { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/repo/scripts/task"
cp "$repo/scripts/task/repo-blobs.sh" "$tmp/repo/scripts/task/"
cd "$tmp/repo" || exit 2
git init -q .; git config user.email fixture@test; git config user.name fixture
git add scripts/task/repo-blobs.sh; git commit -qm init

fail=0

# 1. over-MAX blob in history
python3 -c "open('$tmp/repo/big.bin','w').write('x' * 2048)"
git add big.bin; git commit -qm big
out=$(MAX=1024 bash scripts/task/repo-blobs.sh --history 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'big.bin'; then
  echo "ok   committed over-MAX blob refused by --history, named, exit 1"
else
  echo "FAIL history seed: rc=$rc — expected exit 1 naming big.bin" >&2
  echo "$out" | tail -4; fail=1
fi

# 2. blob staged but not yet committed — index mode catches it pre-commit
git reset -q HEAD^
git add big.bin
out=$(MAX=1024 bash scripts/task/repo-blobs.sh --index 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'big.bin'; then
  echo "ok   staged over-MAX blob refused by --index, named, exit 1"
else
  echo "FAIL index seed: rc=$rc — expected exit 1 naming big.bin" >&2
  echo "$out" | tail -4; fail=1
fi

# 3. the same path inside ALLOW passes — the exception channel is real
out=$(MAX=1024 ALLOW='big.bin' bash scripts/task/repo-blobs.sh --index 2>&1); rc=$?
if [ $rc -eq 0 ] && echo "$out" | grep -q 'allowed'; then
  echo "ok   ALLOW glob admits a deliberate exception, printed, exit 0"
else
  echo "FAIL ALLOW case: rc=$rc — expected exit 0 with an allowed line" >&2
  echo "$out" | tail -4; fail=1
fi

# 4. the live tree is designed-red in --history. The two shipped plates are
# constant; whether the year-old skyline/STL pair is also reachable depends on
# which archive refs this clone carries, because --history audits every ref.
# Both shapes are the same legacy record. The honest live assertion is
# discrimination — the plates must be present, every extra row must be one of
# those two known legacy paths, and anything else is new drift.
plates="wallpapers/nixconfig-dark.png wallpapers/nordic-fjord-blue-hour.png"
legacy="$plates shaoyanji-2025-github-skyline.stl modules/global/wallpaper.jpg"
out=$(cd "$repo" && bash scripts/task/repo-blobs.sh --history 2>&1); rc=$?
overs=$(printf '%s' "$out" | grep -c 'OVER')
new_drift=0
plates_seen=0
for p in $(printf '%s' "$out" | grep 'OVER' | awk '{print $3}'); do
  case " $legacy " in *" $p "*) : ;; *) new_drift=1 ;; esac
  case " $plates " in *" $p "*) plates_seen=$((plates_seen + 1)) ;; esac
done
if [ $rc -eq 1 ] && [ "$plates_seen" -eq 2 ] && [ "$overs" -ge 2 ] && [ "$overs" -le 4 ] && [ "$new_drift" -eq 0 ]; then
  echo "ok   live tree --history names the shipped plates and only known legacy extras, no new drift"
else
  echo "FAIL live tree: rc=$rc overs=$overs plates_seen=$plates_seen new_drift=$new_drift — expected rc=1, both plates, no unknown blobs" >&2
  printf '%s' "$out" | grep 'OVER' | head -6; fail=1
fi

[ "$fail" = 0 ] && echo "repo-blobs:test: all cases pass"
exit "$fail"

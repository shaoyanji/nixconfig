#!/usr/bin/env bash
# Edit one encrypted file in the secrets repo, commit it, and push master — the
# push is asserted by push-guard.sh both ways (checks:push-guard:callers).
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <secrets_dir> <encrypted_file> <commit_message>" >&2
  exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
guard="$script_dir/push-guard.sh"
secrets_dir="$1"
encrypted_file="$2"
commit_message="$3"

sops edit "$secrets_dir/$encrypted_file"
(
  cd "$secrets_dir"
  git add "$encrypted_file"
  git commit -m "$commit_message"
  bash "$guard" origin master
  git push origin HEAD:master
  bash "$guard" --post origin master
)

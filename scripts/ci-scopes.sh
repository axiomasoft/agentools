#!/usr/bin/env bash
# Maps changed paths to CI scopes so pull requests only run affected jobs.
# Usage: ci-scopes.sh <base-ref>   (no argument = every scope, e.g. on main)
# Prints `scope=true|false` lines; CI appends them to $GITHUB_OUTPUT.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

scopes=(php dart conformance platform tools)
declare -A hit=()
all() { for s in "${scopes[@]}"; do hit[$s]=1; done; }

if [ "$#" -eq 0 ] || [ -z "$1" ]; then
  all
else
  while IFS= read -r path; do
    case "$path" in
      # Protocol and pipeline inputs affect every implementation.
      spec/*|fixtures/*|.github/*|.ci/*|scripts/*|api/*) all ;;
      php/*) hit[php]=1; hit[dart]=1; hit[conformance]=1; hit[platform]=1 ;;
      dart/*) hit[dart]=1; hit[conformance]=1 ;;
      conformance/platform/*|examples/platform/*) hit[platform]=1 ;;
      conformance/*) hit[conformance]=1 ;;
      packages/*|extensions/*|docs/platform/*) hit[platform]=1 ;;
      tools/*|tests/*) hit[tools]=1; hit[conformance]=1 ;;
      verification/*|benchmarks/*|consumers/*) hit[tools]=1 ;;
    esac
  done < <(git diff --name-only "$1"...HEAD)
fi

for s in "${scopes[@]}"; do
  if [ -n "${hit[$s]:-}" ]; then echo "$s=true"; else echo "$s=false"; fi
done

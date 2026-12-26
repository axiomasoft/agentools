#!/usr/bin/env bash
# Maps changed paths to CI scopes so pull requests only run affected jobs.
# Usage: ci-scopes.sh <base-ref>   (no argument = every scope, e.g. on main)
# Prints `scope=true|false` lines; CI appends them to $GITHUB_OUTPUT.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

scopes=(php dart rust conformance platform tools)
declare -A hit=()
all() { for s in "${scopes[@]}"; do hit[$s]=true; done; }

emit_scopes() {
  for s in "${scopes[@]}"; do
    echo "$s=${hit[$s]:-false}"
  done
}

classify() {
  while IFS= read -r -d '' path; do
    case "$path" in
      docs/platform/*) hit[platform]=true; hit[tools]=true ;;
      docs/user/*.md|docs/developer/*.md|README.md|SECURITY.md|SUPPORT.md) ;;
      dart/*) hit[dart]=true; hit[conformance]=true; hit[tools]=true ;;
      rust/*) hit[rust]=true; hit[conformance]=true; hit[tools]=true ;;
      packages/agentools-bot/*) hit[platform]=true; hit[rust]=true; hit[tools]=true ;;
      extensions/*|examples/platform/*) hit[platform]=true; hit[tools]=true ;;
      *) all ;;
    esac
  done
  emit_scopes
}

if [ -z "${1:-}" ]; then
  all
  emit_scopes
else
  # Include both sides of renames. Pipefail propagates a missing merge base.
  git diff --no-renames --name-only -z "$1"...HEAD -- | classify
fi

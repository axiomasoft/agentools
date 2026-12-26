#!/usr/bin/env bash
# Local checks in tiers. Run the narrowest tier that covers your change;
# the full matrix (PHP 8.4/8.5, PostgreSQL suites, compat resolutions,
# security scans) runs in CI. See docs/developer/testing.md.
#
#   scripts/check.sh fast            policy, spec lint, PHPStan, dart analyze, rust clippy (~1 min)
#   scripts/check.sh php             PHP SDK tests + PHPStan
#   scripts/check.sh dart            both Dart packages: analyze + test
#   scripts/check.sh rust            Rust workspace: fmt, clippy, tests
#   scripts/check.sh conformance     runner tests, reference conformance, semantic parity
#   scripts/check.sh platform <dir>  one platform package, e.g. packages/agentools-core
#   scripts/check.sh tools           Python gate self-tests
#   scripts/check.sh all             every tier above except platform (slow)
#
# Dependencies must be installed first: bash scripts/ci-bootstrap.sh
# PostgreSQL-backed tests skip locally unless AGENTOOLS_TEST_PG_DSN points at an
# isolated, marked test database (see docs/developer/testing.md).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

step() { printf '\n==> %s\n' "$*"; }

fast() {
  step "policy"
  python3 tools/ci_policy.py check-lock
  python3 tools/ci_policy.py check-workflows
  python3 tools/ci_matrix.py validate
  step "spec lint and derived artifacts"
  python3 tools/ci_gate.py --layer 1
  python3 tools/ci_gate.py --layer 2
  python3 tools/validate_adversarial_contract.py
  python3 tools/package_surface.py validate-contract
  python3 scripts/check-doc-links.py
  step "PHPStan"
  composer validate --strict --working-dir=php
  composer analyse --working-dir=php
  step "dart format and analyze"
  dart format --output=none --set-exit-if-changed dart/agentools dart/agentools_mcp_dart
  (cd dart/agentools && dart analyze --fatal-infos)
  (cd dart/agentools_mcp_dart && dart analyze --fatal-infos)
  step "rust format and clippy"
  (cd rust && cargo fmt --all -- --check)
  (cd rust && cargo clippy --workspace --all-targets --all-features -- -D warnings)
}

php_tier() {
  step "PHP SDK"
  composer test --working-dir=php
  composer analyse --working-dir=php
}

dart_tier() {
  for package in dart/agentools dart/agentools_mcp_dart; do
    step "$package"
    (cd "$package" && dart analyze --fatal-infos && dart test)
  done
}

rust_tier() {
  step "Rust workspace"
  (cd rust && cargo fmt --all -- --check && cargo clippy --workspace --all-targets --all-features -- -D warnings && cargo test --workspace --all-features)
}

conformance_tier() {
  step "conformance"
  python3 tools/ci_gate.py --layer 3
  python3 tools/ci_gate.py --layer 4
  conformance/bin/semantic-parity
}

platform_tier() {
  local package="${1:?usage: scripts/check.sh platform <package-dir>}"
  step "$package"
  composer install --working-dir="$package" --no-interaction --prefer-dist
  composer analyse --working-dir="$package"
  composer test --working-dir="$package"
}

tools_tier() {
  step "gate self-tests"
  python3 -m ruff check tools tests/tools conformance/platform conformance/voice_v1
  python3 -m mypy tools
  python3 tools/validate_hardening_manifests.py
  python3 tools/ci_policy.py test
  python3 -m pytest -q -n auto --durations=10 tests/tools tools/tests
  python3 -m pytest -q conformance/platform/test_harness.py
}

case "${1:-fast}" in
  fast) fast ;;
  php) php_tier ;;
  dart) dart_tier ;;
  rust) rust_tier ;;
  conformance) conformance_tier ;;
  platform) shift; platform_tier "$@" ;;
  tools) tools_tier ;;
  all) fast; php_tier; dart_tier; rust_tier; conformance_tier; tools_tier ;;
  *) sed -n '2,17p' "$0"; exit 2 ;;
esac

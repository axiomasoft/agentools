#!/usr/bin/env bash
# Focused checks a developer can run without GitHub. Calls the existing tools.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
bash scripts/ci-bootstrap.sh
python3 tools/ci_gate.py --layer 1
python3 tools/ci_gate.py --layer 2
python3 tools/validate_adversarial_contract.py
python3 tools/package_surface.py validate-contract
composer validate --strict --working-dir=php
composer test --working-dir=php
composer analyse --working-dir=php
(cd dart/agentools && dart analyze --fatal-infos && dart test)
(cd dart/agentools_mcp_dart && dart analyze --fatal-infos && dart test)
php conformance/bin/semantic-parity

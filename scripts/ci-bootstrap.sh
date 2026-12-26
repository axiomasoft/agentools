#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
composer install --working-dir=php --no-interaction --prefer-dist
# PHPUnit loads platform model fixtures through this package autoload.
# platform-core is not a runtime dependency of agentools/sdk.
composer install --working-dir=packages/agentools-core --no-dev --no-interaction --prefer-dist
composer install --working-dir=packages/agentools-bot --no-interaction --prefer-dist
composer install --working-dir=conformance --no-interaction --prefer-dist
(cd dart/agentools && dart pub get)
(cd dart/agentools_mcp_dart && dart pub get)
(cd rust && rustup show active-toolchain >/dev/null 2>&1 && cargo build -p agentools-conformance || true)
npm ci --ignore-scripts --prefix conformance/mcp
conformance/mcp/node_modules/.bin/conformance --version

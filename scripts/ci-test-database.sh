#!/usr/bin/env bash
# Creates the restricted role and marked database the PostgreSQL suites
# require before they mutate anything. CI only: the service container is
# disposable and owned by the job.
set -euo pipefail
: "${GITHUB_ACTIONS:?This script prepares a disposable CI service database}"
: "${PG_PASSWORD:?PG_PASSWORD is required}"
export PGPASSWORD="$PG_PASSWORD"
psql -h 127.0.0.1 -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
CREATE ROLE agentools LOGIN PASSWORD 'agentools-test';
CREATE DATABASE agentools_test_ci OWNER agentools;
COMMENT ON DATABASE agentools_test_ci IS 'agentools:isolation:v1:agentools_test_ci:agentools';
SQL

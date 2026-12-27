# Testing and CI

Run the narrowest local tier that covers your change, push, and let CI run
the full matrix. Heavy evidence (mutation, chaos, resource envelopes,
release candidates) is never part of routine runs.

## Local tiers

Install dependencies once:

```bash
bash scripts/ci-bootstrap.sh          # PHP, conformance, Dart, MCP runner
python3 -m pip install 'jsonschema>=4.18' pyyaml pytest pytest-xdist ruff==0.17.6 mypy==2.4.1
```

| Command | Use it when | Typical time |
| --- | --- | --- |
| `scripts/check.sh fast` | before every push: policy, spec lint, derived artifacts, PHPStan, Dart formatting and analysis, Rust fmt/clippy | under a minute |
| `scripts/check.sh php` | you touched `php/` | seconds |
| `scripts/check.sh dart` | you touched `dart/` | under a minute |
| `scripts/check.sh rust` | you touched `rust/` | seconds |
| `scripts/check.sh conformance` | you touched spec, fixtures, an SDK's behaviour or `conformance/` | a few minutes |
| `scripts/check.sh platform packages/agentools-core` | you touched one platform package or extension | depends on the package |
| `scripts/check.sh tools` | you touched `tools/` or `tests/` | a few minutes |
| `scripts/check.sh all` | rarely; CI does this for you | long |
| `python3 scripts/check-doc-links.py` | you edited Markdown | seconds |

What stays in CI only: the PHP 8.5 lane, PostgreSQL-backed suites (unless you
set up a local test database), lowest/latest dependency resolution and the
OSV/Gitleaks scans.

## CI pipeline

`.github/workflows/ci.yml` runs on pull requests, pushes to `main` and on
manual dispatch.

```mermaid
flowchart LR
    changes["changes<br/>diff to scopes"] --> php & dart & rust & conf & platform & tools & compat
    lintspec["lint: spec and pipeline"] --> php & dart & rust & conf & platform & tools
    lintphp["lint: php"] --> php & conf & platform & compat
    lintdart["lint: dart"] --> dart & conf & compat
    lintrust["lint: rust"] --> rust
    security["security: OSV (15 lockfiles), Gitleaks"]
    php["php sdk<br/>8.4, 8.5 + PostgreSQL"]
    dart["dart sdk<br/>core, mcp"]
    rust["rust workspace<br/>tests, JCS fuzz, voice parity"]
    conf["conformance<br/>layers 3-4, semantic parity"]
    platform["platform<br/>9 packages + PostgreSQL"]
    tools["tools<br/>gate self-tests"]
    compat["compat<br/>lowest / latest"]
    php & dart & rust & conf & platform & tools & compat & security & lintspec & lintphp & lintdart & lintrust --> gate{{"CI gate"}}
```

- **changes** maps the pull-request diff to scopes with `scripts/ci-scopes.sh`.
  Spec, fixtures and pipeline changes select everything; docs-only changes
  run only the lint and security jobs. Pushes to `main` and manual runs test
  everything.
- **lint** jobs and **security** start immediately and in parallel; test jobs
  wait for the lint jobs they depend on, so a type error fails in about a
  minute instead of after the full matrix.
- **CI gate** is the single check to mark as required in branch protection.
  It fails if any job failed or was cancelled and accepts jobs skipped by scope.
- All jobs use `.github/actions/setup` for toolchains and dependencies
  (including Rust via `rustup` and `rust/rust-toolchain.toml`).
  Every third-party action is pinned by commit SHA and must match
  `.ci/supply-chain-lock.json`; `python3 tools/ci_policy.py check-workflows`
  enforces it. The OSV scanner checks all 15 lockfiles across PHP, Dart,
  Node.js, and Rust listed in `tools/ci_matrix.py`.

When a job fails, rerun only the failed jobs from the run page (or
`gh run rerun <run-id> --failed`), not the whole workflow.

### Other workflows

| Workflow | Trigger | Purpose |
| --- | --- | --- |
| `extended.yml` | weekly, manual | mutation, adversarial corpus, storage chaos, resource envelopes |
| `private-rc.yml` | manual on `main` | release-candidate subjects, SBOM and acceptance evidence |

See [Release evidence](release-evidence.md).

## PostgreSQL test database

PostgreSQL suites refuse to run against an arbitrary database. They require
a dedicated database owned by a role without superuser, `CREATEDB` or
`CREATEROLE`, carrying an isolation marker comment:

```sql
CREATE ROLE agentools LOGIN PASSWORD 'agentools-test';
CREATE DATABASE agentools_test_local OWNER agentools;
COMMENT ON DATABASE agentools_test_local
  IS 'agentools:isolation:v1:agentools_test_local:agentools';
```

Then export the connection and, if skips should fail, the required flag:

```bash
export AGENTOOLS_TEST_PG_DSN='pgsql:host=127.0.0.1;port=54340;dbname=agentools_test_local'
export AGENTOOLS_TEST_PG_USER=agentools
export AGENTOOLS_TEST_PG_PASSWORD=agentools-test
export AGENTOOLS_TEST_PG_REQUIRED=1
```

Without `AGENTOOLS_TEST_PG_DSN`, the platform PostgreSQL runners start a
throwaway `postgres:17` container through Docker. Never point these
variables at a development or production database.

## Load and resource benchmarks

Benchmarks are a separate tool and never run in routine CI:

```bash
python3 tools/resource_gate.py test   # self-test of the gate
python3 tools/resource_gate.py run    # PHP and Dart workloads, writes receipts
```

The workloads live in `benchmarks/php/run_workload.php` and
`dart/agentools/benchmark/run_workload.dart`. Timing limits are compared only
on a host with a matching fingerprint.

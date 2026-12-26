# Development

AgenTools is protocol-first. A change is complete only when the protocol
text, the shared fixtures, both SDKs, the conformance evidence and every
generated artifact still agree.

## Source of truth

```mermaid
flowchart TD
    A["1. spec/v1<br/>normative rules and JSON Schema"] --> B["2. fixtures/v1<br/>executable vectors and golden files"]
    B --> C["3. php/, dart/agentools, dart/agentools_mcp_dart<br/>implementations of the documented API"]
    C --> D["4. conformance/ and generated receipts<br/>prove observable behaviour"]
```

When layers disagree, the higher layer wins: fix the implementation and every
affected consumer. Never make a gate green by weakening a fixture, skipping a
check or widening an allowlist.

The PHP platform (`spec/platform/v1`, `fixtures/platform/v1`, `packages/`,
`extensions/`, `conformance/platform`) follows the same order on its own
contract. Its gate is `tools/platform_gate.py`.

## Change-impact matrix

| You changed | Also update | Run at least |
| --- | --- | --- |
| A protocol rule, schema or fixture | spec text, fixture, reference/PHP/Dart behaviour, semantic manifest, revision lock | `scripts/check.sh fast`, `scripts/check.sh conformance` |
| PHP SDK (`php/`) | tests, PHPStan, affected conformance | `scripts/check.sh php` |
| Dart SDK (`dart/agentools`) | tests, analysis, affected conformance | `scripts/check.sh dart` |
| Dart MCP companion | MCP applicability receipt | `scripts/check.sh dart`, `python3 tools/mcp_applicability.py --check` |
| Rust workspace (`rust/`) | cargo fmt, clippy, workspace tests, conformance adapter | `scripts/check.sh rust` |
| A platform package or extension | its tests and PHPStan, platform contract data | `scripts/check.sh platform <dir>` |
| CI, dependencies or security policy | `.ci/supply-chain-lock.json`, workflow policy | `scripts/check.sh fast` (policy), then CI |
| Gate tooling (`tools/`) | gate self-tests | `scripts/check.sh tools` |
| Documentation | links | `python3 scripts/check-doc-links.py` |

Details of every tier and of CI are in [Testing and CI](testing.md).

## Generated files

Never hand-edit generated output. Change the source and run the owner:

| Output | Owner command |
| --- | --- |
| `spec/v1/semantic-manifest.json` | `python3 tools/semantic_manifest.py` |
| `spec/v1/revision.lock.json` | `python3 tools/revision_lock.py` |
| PHP/Dart/reference projection catalogs | `python3 tools/projection_catalog.py` |
| MCP applicability matrix | `python3 tools/mcp_applicability.py` |
| Official MCP receipts | `conformance/mcp/bin/run` |
| Integrated conformance receipts | `conformance/bin/integrated-gate` or `python3 tools/ci_gate.py --all` |
| Resource receipts | `python3 tools/resource_gate.py run` |
| Release-candidate, SBOM and acceptance receipts | the matching `tools/*_gate.py run` command, see [Release evidence](release-evidence.md) |

After generating, rerun the owner in check mode where it has one and review
the diff. Timestamps and host fingerprints in receipts are evidence, not a
reason to refresh unrelated baselines.

## Monorepo dependencies

Packages inside the repository depend on each other through Composer path
repositories at `dev-main` and Dart `path:` dependencies. There are no
pinned inter-package version numbers until versions are stabilised.

## Conventions

- PHP: `declare(strict_types=1)`, `final readonly` value objects, enums for
  closed sets, PHPStan level max.
- Dart: `dart analyze --fatal-infos`, no imports of another package's `lib/src`.
- Code, comments, commit messages and package documentation are in English.
- Commits follow Conventional Commits and explain why, not only what.
- Do not commit local tool state, AI assistant configuration, plans or audit
  dumps; `.gitignore` lists the known ones.
- PostgreSQL tests must only ever run against an isolated, marked test
  database (see [Testing and CI](testing.md#postgresql-test-database)).

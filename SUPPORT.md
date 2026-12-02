# Support

There is no public support SLA. Response expectations for commercial users
are agreed outside this repository.

## What is supported

| | |
| --- | --- |
| License | Proprietary ([LICENSE](LICENSE)); packages are distributed privately from this repository, not through Packagist or pub.dev |
| PHP | `agentools/sdk` and the platform packages on PHP 8.4 and 8.5 |
| Dart | `agentools` and `agentools_mcp_dart` on Dart 3.13.7 |
| Protocol | revision `v1` only |
| Database | PostgreSQL 18 for the durable stores and `agentools/platform-postgres`; the v1 schema is installed once, see [schema install](docs/user/schema.md) |
| API | symbols in the `stable` tier of `api/package-surface-v1.json` |

## What is not supported

- Using `AgenTools\TestKit\`, `AgenTools\Reference\`, `agentools/platform-testing`
  or the Dart testkit library in production code.
- In-memory stores as production defaults.
- Schema upgrades or downgrades: there is only the v1 schema.

## Stability

Versions are not stabilised yet. Symbols in the `advanced`, `internal`,
`testkit` and `reference` tiers may change between commits; `stable` entries
change only together with `api/package-surface-v1.json` and the conformance
fixtures.

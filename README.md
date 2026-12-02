# AgenTools

Protocol-first agent + tools + scenarios for business applications: a normative
specification aligned with Model Context Protocol (MCP) ideas, plus native PHP and
Dart SDKs verified by shared conformance fixtures.

The repository is **private and proprietary** (`LICENSE`). Packages use Composer
`proprietary` and Dart `publish_to: none` until an owner `[OWNER-GATE:G-RELEASE]`
decision. There is no public registry installation URL in this distribution.

## Supported revision

| Artifact | Revision / pin |
|:--|:--|
| Agentools spec | `v1` under `spec/v1/` |
| Protocol fixtures | `fixtures/v1/` |
| MCP vendor pin | `2026-07-28` (distinct from the Agentools spec revision) |

Cross-language semantics, JCS oracle results, and **official MCP scenario
compatibility** are separate evidence classes. Documentation describes
applicability; it does not claim upstream MCP certification.

## Repository layout

| Path | Role |
|:--|:--|
| `spec/` | Protocol revision `v1`, JSON Schema, glossary |
| `fixtures/` | Language-neutral vectors and golden files |
| `conformance/` | Runner and adapters exercising fixtures |
| `php/` | PHP SDK (`agentools/sdk`, `AgenTools\`) |
| `dart/agentools/` | Dart core SDK |
| `dart/agentools_mcp_dart/` | MCP companion (private-paired; path dependency on core) |
| `tools/` | Spec linters, CI gates, release acceptance helpers |

## Documentation

| | |
|:--|:--|
| Getting started | [Introduction](docs/getting-started/introduction.md) · [Installation](docs/getting-started/installation.md) · [Quick start](docs/getting-started/quick-start.md) |
| Concepts | [Tools and scenarios](docs/concepts/tools-and-scenarios.md) · [Actions and idempotency](docs/concepts/actions-and-idempotency.md) · [Confirmation](docs/concepts/confirmation.md) · [Events](docs/concepts/events.md) · [Glossary](docs/concepts/glossary.md) |
| Guides | [Use cases](docs/guides/use-cases.md) · [PHP SDK](docs/guides/php-sdk.md) · [Dart SDK](docs/guides/dart-sdk.md) · [Laravel](docs/guides/laravel.md) · [PostgreSQL](docs/guides/postgres.md) · [Model adapter](docs/guides/model-adapter.md) · [Testing](docs/guides/testing.md) |
| Reference | [Packages](docs/reference/packages.md) · [Configuration](docs/reference/configuration.md) · [Errors](docs/reference/errors.md) |

The host owns authentication, authorization, and transactions. History, delivery, schedules, and admin UI are extension points in the host package. This repository does not contain a chat, course, or media product.

## Installation (private)

See [Installation](docs/getting-started/installation.md) for a path or VCS install.
[docs/installation.md](docs/installation.md) remains the shorter private-install note.
Production deployments require durable PostgreSQL adapters for token replay, idempotency fencing, and event storage where those guarantees apply.
In-memory stores are testkit-only.

A copyable host is [examples/toolkit](examples/toolkit/README.md). It owns one tool and the confirmation ports, then asks the SDK to run a scenario, accept the confirmation, and replay the same idempotency key:

```bash
php examples/toolkit/run.php
```

For the private platform, start with the [platform quickstart](docs/platform/quickstart.md):
it links a runnable headless read, direct Action submission and the managed Laravel
entrypoint. The [downstream contract handoff](docs/platform/downstream-handoff.md)
records owner prerequisites and the limits of local evidence.

## Operations

- [PostgreSQL](docs/guides/postgres.md) — one schema install for the postgres adapter
- [docs/migrations.md](docs/migrations.md) — one v1 schema install; no upgrade or downgrade
- [docs/operations.md](docs/operations.md) — backup, token/key rotation, revocation runbooks

## Security and support

- [SECURITY.md](SECURITY.md) — vulnerability reporting (no public SLA)
- [SUPPORT.md](SUPPORT.md) — supported tuples and lifecycle limits
- [CHANGELOG.md](CHANGELOG.md) · [RELEASE_NOTES.md](RELEASE_NOTES.md)

Package API surfaces: [php/API.md](php/API.md), [dart/agentools/API.md](dart/agentools/API.md),
[dart/agentools_mcp_dart/API.md](dart/agentools_mcp_dart/API.md).

## Guarantees (summary)

Observable guarantees and explicit non-promises are catalogued in the hardening
contracts (for example confirmation gates, durable token consume, lease fencing,
event-store collision rules). **Exactly-once external side effects are not
promised**; integrators must cooperate for at-most-once semantics.

Release acceptance uses digest-qualified evidence (`tools/release_acceptance.py`);
private readiness does not authorize public publication.

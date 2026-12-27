# AgenTools

AgenTools is a protocol for letting an AI agent call business tools safely,
with native PHP, Dart, and Rust implementations. The protocol defines tools,
linear scenarios, confirmed actions, idempotent retries and an append-only
action journal; shared fixtures and a conformance runner keep all
implementations behaving identically.

The protocol follows Model Context Protocol (MCP) ideas, but this repository
does not claim upstream MCP certification. Exactly-once external side effects
are not promised: idempotency fences and replays results, and the host must
cooperate for at-most-once effects.

License: proprietary (see [LICENSE](LICENSE)). The packages are not published
to Packagist or pub.dev; install them from a reviewed checkout.

## How it fits together

```mermaid
flowchart LR
    spec["spec/v1<br/>protocol text, JSON Schema"] --> fixtures["fixtures/v1<br/>language-neutral vectors"]
    fixtures --> php["php/<br/>PHP SDK"]
    fixtures --> dart["dart/agentools<br/>Dart SDK"]
    fixtures --> rust["rust/<br/>Rust workspace"]
    php --> conformance["conformance/<br/>runner + adapters"]
    dart --> conformance
    rust --> conformance
    php --> platform["packages/ + extensions/<br/>PHP platform: PostgreSQL, Laravel, model adapter"]
    dart --> mcp["dart/agentools_mcp_dart<br/>MCP transport"]
```

| Path | What it is |
| --- | --- |
| `spec/` | Protocol revision `v1` and the platform contract (`spec/platform/v1`) |
| `fixtures/` | Shared vectors and golden files every implementation must pass |
| `php/` | PHP SDK `agentools/sdk` (`AgenTools\`) |
| `dart/agentools/` | Dart SDK `package:agentools/agentools.dart` |
| `dart/agentools_mcp_dart/` | MCP transport, stateless HTTP guard, and MRTR state sealer for Dart |
| `rust/` | Rust workspace (`agentools-core`, `agentools-store-sqlite`, `agentools-runtime`, `agentools-voice-loqum`, `agentools-bot`, `agentools-conformance`), pinned via `rust/rust-toolchain.toml` |
| `packages/`, `extensions/` | PHP platform packages: actions, PostgreSQL, Laravel, model adapter, testing, `agentools-bot`, knowledge, scheduler, Filament |
| `conformance/` | Conformance runner, reference adapter and MCP scenario runner |
| `examples/` | Runnable hosts (`examples/toolkit` is the smallest) |
| `tools/`, `verification/` | Spec linters, CI gates and release-evidence tooling |

## Quick start

```bash
composer install --working-dir=php
php examples/toolkit/run.php
```

The toolkit example owns one tool and the confirmation ports, runs a scenario,
accepts the confirmation and replays the same idempotency key. Continue with
the [quick start](docs/user/quick-start.md).

## Documentation

Start at the [documentation index](docs/README.md).

- **Using AgenTools:** [introduction](docs/user/introduction.md),
  [installation](docs/user/installation.md), [PHP SDK](docs/user/guides/php-sdk.md),
  [Dart SDK](docs/user/guides/dart-sdk.md), [PostgreSQL](docs/user/guides/postgres.md),
  [Laravel](docs/user/guides/laravel.md), [operations](docs/user/operations.md).
- **Working on AgenTools:** [development](docs/developer/development.md),
  [architecture](docs/developer/architecture.md), [testing and CI](docs/developer/testing.md).

API surfaces: [PHP](php/API.md), [Dart](dart/agentools/API.md),
[Dart MCP](dart/agentools_mcp_dart/API.md).

## Requirements

| | Supported |
| --- | --- |
| PHP | 8.4, 8.5 |
| Dart | 3.13.7 |
| Rust | 1.99.1 (pinned in `rust/rust-toolchain.toml`) |
| PostgreSQL | 18, for durable stores and the platform packages |
| Laravel | 12, only for `agentools/platform-laravel` |
| Node.js | 26, only for the MCP conformance runner |

## Security and support

Report vulnerabilities as described in [SECURITY.md](SECURITY.md). Support scope
is in [SUPPORT.md](SUPPORT.md).

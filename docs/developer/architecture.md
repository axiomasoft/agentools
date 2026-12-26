# Architecture

## Layers

```mermaid
flowchart TB
    subgraph Protocol
        spec["spec/v1<br/>rules + JSON Schema"]
        fixtures["fixtures/v1<br/>vectors, golden files, harness cases"]
    end
    subgraph SDKs
        php["php/<br/>agentools/sdk"]
        dartcore["dart/agentools"]
        dartmcp["dart/agentools_mcp_dart"]
        rustcore["rust/crates/agentools-core"]
    end
    subgraph Platform["Platform & Bot Runtimes"]
        core["platform-core<br/>actions, context, ports"]
        pg["platform-postgres<br/>schema + repositories"]
        laravel["platform-laravel<br/>composition"]
        model["platform-model-adapter<br/>HTTP model transport"]
        bot["agentools-bot (PHP & Rust)<br/>SQLite store, Loqum voice/1"]
        testing["platform-testing<br/>fakes (dev only)"]
        ext["extensions/<br/>knowledge, scheduler, filament"]
    end
    subgraph Evidence
        conf["conformance/<br/>runner, reference adapter"]
        gates["tools/<br/>_spec_lint, _platform_gate, CI gates"]
    end
    spec --> fixtures
    fixtures --> php & dartcore & rustcore
    dartcore --> dartmcp
    php --> core & bot
    rustcore --> bot
    core --> pg & model & laravel & testing & ext
    pg --> laravel
    model --> laravel
    php & dartcore & rustcore --> conf
    fixtures --> conf
    gates --> spec & fixtures & conf
```

- The **SDKs** implement the protocol: tool descriptors, `ScenarioRunner`,
  `ConfirmationService`, `IdempotencyCoordinator`, `EventStore` and the
  PostgreSQL stores. In-memory stores are test-only.
- The **platform** is a server vocabulary on top of the PHP SDK: direct
  actions, execution context, host authorization, model transport, history,
  scheduling and delivery ports. `platform-core` depends on PHP only and
  never opens a connection; storage lives in `platform-postgres`.
- The **host application** owns authentication, authorization and business
  transactions. Durable adapters either own one store transaction or join a
  transaction the host opened.

## How parity is proven

```mermaid
flowchart LR
    vectors["fixtures/v1 vectors"] --> runner["conformance/bin/run"]
    runner -->|harness protocol 1.1<br/>start, config, run x N, stop| ref["reference adapter"]
    runner --> phpad["PHP adapter"]
    runner --> dartad["Dart adapter"]
    runner --> rustad["Rust adapter"]
    ref & phpad & dartad & rustad --> reports["reports per level"]
    reports --> parity["conformance/bin/semantic-parity<br/>same case set, zero failures"]
```

The runner owns fixtures and expectations; an adapter only implements the
behaviour and talks the harness protocol over stdout. The reference adapter
is not a source of semantics: the frozen revision and vector corpus are.

## Packages

| Package | Path | Namespace / import |
| --- | --- | --- |
| `agentools/sdk` | `php/` | `AgenTools\` |
| `agentools/platform-core` | `packages/agentools-core` | `AgenToolsPlatform\Core\` |
| `agentools/platform-postgres` | `packages/agentools-postgres` | `AgenToolsPlatform\Postgres\` |
| `agentools/platform-laravel` | `packages/agentools-laravel` | `AgenToolsPlatform\Laravel\` |
| `agentools/platform-model-adapter` | `packages/agentools-model-adapter` | `AgenToolsPlatform\ModelAdapter\` |
| `agentools/platform-testing` | `packages/agentools-testing` | `AgenToolsPlatform\Testing\` (dev only) |
| `agentools/bot` | `packages/agentools-bot` | `AgenTools\Bot\` (SQLite store, Loqum voice/1) |
| `agentools` | `dart/agentools` | `package:agentools/agentools.dart` |
| `agentools_mcp_dart` | `dart/agentools_mcp_dart` | path dependency on `agentools` |
| `agentools-*` (Rust) | `rust/crates/*` | `agentools_core`, `agentools_store_sqlite`, `agentools_runtime`, `agentools_voice_loqum`, `agentools_bot`, `agentools_conformance` |

`php/reference` and `php/testkit` are development autoload only and are
excluded from the Composer archive. The public PHP surface is listed in
`api/package-surface-v1.json` and checked by `tools/package_surface.py`.

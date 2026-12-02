# AgenTools documentation

Documentation is split by audience. If you build an application on top of
AgenTools, read **User guide**. If you change this repository, read
**Developer guide**.

## User guide

| Topic | Pages |
| --- | --- |
| Start | [Introduction](user/introduction.md) · [Installation](user/installation.md) · [Quick start](user/quick-start.md) |
| Concepts | [Tools and scenarios](user/concepts/tools-and-scenarios.md) · [Actions and idempotency](user/concepts/actions-and-idempotency.md) · [Confirmation](user/concepts/confirmation.md) · [Events](user/concepts/events.md) · [Glossary](user/concepts/glossary.md) |
| Guides | [Use cases](user/guides/use-cases.md) · [PHP SDK](user/guides/php-sdk.md) · [Dart SDK](user/guides/dart-sdk.md) · [Laravel](user/guides/laravel.md) · [PostgreSQL](user/guides/postgres.md) · [Model adapter](user/guides/model-adapter.md) · [Testing your integration](user/guides/testing.md) |
| Run in production | [Schema install](user/schema.md) · [Operations](user/operations.md) · [Conformance runner](../conformance/README.md) |
| Reference | [Packages](user/reference/packages.md) · [Configuration](user/reference/configuration.md) · [Errors](user/reference/errors.md) · API: [PHP](../php/API.md), [Dart](../dart/agentools/API.md), [Dart MCP](../dart/agentools_mcp_dart/API.md) |

### Request lifecycle at a glance

```mermaid
sequenceDiagram
    participant Model as Model / caller
    participant Host as Host application
    participant SDK as AgenTools SDK
    participant Tool as Tool (host code)
    participant Store as Durable stores

    Model->>Host: propose tool call or scenario
    Host->>Host: authenticate actor, authorize
    Host->>SDK: ConfirmationService::prepare()
    SDK-->>Host: confirmation token (bound to actor, arguments, descriptor)
    Host->>SDK: commit(token, arguments)
    SDK->>Store: consume the single-use token
    SDK-->>Host: verified confirmation
    Host->>SDK: IdempotencyCoordinator::call(tool, arguments, key)
    SDK->>Store: acquire lease for the idempotency key
    SDK->>Tool: ToolPort::call(tool, arguments, key)
    Tool-->>SDK: ToolExecutionResult
    SDK->>Store: store the result under the key
    SDK-->>Host: result (a duplicate key replays the stored result)
```

## Developer guide

| Page | What it covers |
| --- | --- |
| [Development](developer/development.md) | Source-of-truth order, change-impact matrix, generated files |
| [Architecture](developer/architecture.md) | Layers, packages and how conformance proves parity |
| [Testing and CI](developer/testing.md) | What to run locally and when, the CI pipeline, PostgreSQL test databases |
| [Release evidence](developer/release-evidence.md) | The extended and private release-candidate pipelines |
| [Proposals](developer/proposals.md) | Larger redesigns that are recorded but not implemented |
| [Platform contracts](platform/) | Platform package notes and the machine-readable contract data the platform gates read |
| [Specification](../spec/README.md) · [Fixtures](../fixtures/README.md) | Normative protocol text and shared vectors |

---
title: Model adapter
description: Proposal-only HTTP transports. The adapter does not call tools.
---

# Model adapter

`agentools/platform-model-adapter` speaks to a model over HTTP. It requires PHP 8.4 or 8.5 in these docs (Composer allows `>=8.3`), `ext-curl`, `ext-json`, and `agentools/platform-core`.

The transport is proposal-only. `ModelTransport::generate` returns a `ModelResponse`. `stream` yields `ModelEvent` values. No callback executes tools or effects. The durable loop stays in runtime. The Composer extra on this package sets `loop_owner` to `AgenTools Runtime`.

The contract is `spec/platform/v1/models/transport.md`.

See also [PHP SDK](php-sdk.md), [Laravel](laravel.md), and [Errors](../reference/errors.md).

## Ports you implement

| Port | Method | You provide |
| --- | --- | --- |
| `CredentialProvider` | `resolve(Ref $credentialRef, Deployment $deployment): Credential` | The current secret. Do not cache it in the adapter. Do not take it from the user request |
| `CurrentGuard` | `assertAllowed(ModelRequest $request, Deployment $deployment): void` | A fresh permission, admission, deployment, and emergency check. The transport calls it again before IO |

`Credential` checks provider, account, region, tenant, and expiry in `assertBound`. A mismatch throws `ContractViolation` with `ErrorCode::AccessDenied`. `__debugInfo` redacts the key.

## Anthropic transport

`AgenToolsPlatform\ModelAdapter\Anthropic\Transport` implements `ModelTransport`. It sends one Messages request.

```php
use AgenToolsPlatform\ModelAdapter\Anthropic\Transport;
use AgenToolsPlatform\ModelAdapter\Http\CurlTransport;

$transport = new Transport(
    new CurlTransport($caFile),
    $credentials,
    $guard,
);

$response = $transport->generate($request, $deployment);
```

`$request` is a `ModelRequest`. `$deployment` is a `Deployment`. The constructor's optional clock defaults to `SystemClock`. `CurlTransport` uses a verified TLS peer, does not follow redirects, and does not retry. The default response cap is 8388608 bytes. Pass a CA file when the process trust store is not enough. An empty CA path throws.

Constants on `Transport`:

| Constant | Value |
| --- | --- |
| `VERSION` | `anthropic-messages/2026-10-21+adapter.1` |
| `API_VERSION` | `2026-10-21` |
| `ENDPOINT` | `https://api.anthropic.com/v1/messages` |

`TransportPreflight::check` runs before encode. Unsupported or unverified capability evidence fails as `ErrorCode::CapabilityUnavailable` before any socket. There is no config key that turns that check off.

## Request shape

`ModelRequest` requires an `InvocationId`, a non-empty list of `ModelMessage`, a context snapshot ref and hash, a credential ref, and a deadline. System text, policy text, projected tools, output schema, generation options, and cache intent are separate fields. Tool definitions are data on the request. The adapter does not call them.

Refs must share the invocation tenant. Duplicate projected tool names throw `InvalidArgumentException`.

`generate` returns the terminal `ModelResponse` from the exchange. If the exchange ends without one, it throws `LogicException`. `stream` returns the `iterable` of `ModelEvent` from that same exchange. A partial or missing provider result stays partial. The adapter does not fill usage with zero.

## Bridge to LlmPort

If you still have an `LlmPort`, adapt in the SDK, not by editing `respond`:

```php
use AgenTools\Platform\Models\ModelTransportLlmPort;

$legacy = new ModelTransportLlmPort($transport, $deployment, $mapper);
$legacy->respond($input);
```

`LegacyModelMapper` is your class. It must reject values it cannot represent. There is no universal envelope. The bridge calls `generate` once.

Dart mirrors the values in `package:agentools/platform_models.dart`. It does not route them through `ScenarioRunner`.

## What this package will not do

- It will not decide which deployment is allowed. `CurrentGuard` does.
- It will not confirm an action or append the journal.
- It will not hide a provider error inside a successful tool result. Normalized failures use `PlatformError`. See [Errors](../reference/errors.md).

# PHP SDK: proposed changes

Changes found while reviewing `php/` that are larger than a local fix: they change a
public contract, need a decision at the specification level, or touch another package.
Each entry names the current behaviour, the risk and the proposed direction.

## Contracts

### Typed outcome in `ConfirmationTokenStore::refineOutcome()`

`refineOutcome(string $tenantId, string $tokenId, string $outcome)` still takes a string.
`TokenConsumeOutcome` now validates every value in the SDK stores, but an implementation
outside the SDK can still receive any string. Proposal: change the parameter to
`TokenConsumeOutcome` together with `packages/agentools-postgres`
(`ScopedReplayStore`), which implements the interface.

### `Clock` instead of `?\Closure` in `IdempotencyCoordinator`

The coordinator takes its time source as an untyped closure and checks the return type at
run time, while every other component takes the `Contracts\Clock` interface. Proposal:
accept `?Clock`, and migrate `packages/agentools-testing` and the PHP tests that pass
closures today.

### Single-case `TokenConsumeAdmission`

`ConfirmationTokenStore::consume()` returns an enum with the single case `Accepted`;
every refusal is an exception. The return value carries no information. Proposal: return
`void` at the next contract revision, or add the refusal cases and stop throwing for
expected outcomes. Either way it is a breaking change of a public interface.

## Security

### Token consumed before policy and authorization (`ConfirmationService::commit`)

The token is marked as presented before the current policy, approvals and authorization are
re-checked, so a refused commit spends the token and the user has to prepare a new one.
This is fail-closed and the refusal reason is recorded through `TokenConsumeOutcome`, but
it should be confirmed against the confirmation-security contract rather than left implicit.

### `AuditRedaction` admits any `*_id` and `*_digest` value

Payload fields are allowed by name: a key ending in `_id` or `_digest` accepts any
non-empty string. An e-mail address stored as `customer_id` passes. Proposal: require
identifier-shaped values (bounded length, no whitespace or `@`) for those suffixes, which
needs a fixture update in `fixtures/hardening` and the same rule in Dart.

### Default-allow in the reference `RegistryToolPort`

An empty `permissions_hint` allows the call. The specification makes the hint advisory
(TLP-16), so this is spec-conformant, but the reference adapter is what integrators copy.
Proposal: make the reference adapter deny by default and document how to opt in.

## Reliability

### Lease renewal during long tool calls

`IdempotencyCoordinator` renews the lease once, right before invoking the tool. A tool call
that outlives the lease (30 seconds by default) can be taken over by another worker. PHP has
no background timer in a synchronous call, so the options are a cooperative heartbeat
callback passed to the tool, or documenting that `leaseDuration` must exceed the worst-case
tool latency.

## Structure

### Several reference types per file

`reference/Confirmation/SliceConfirmationDependencies.php` declares nine classes and two
other reference files declare two each. They load only because the file is included for
the main class. Production code (`src/`) is now one type per file and a test enforces it;
the same rule could be applied to `reference/` once its consumers are adjusted.

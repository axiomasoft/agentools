# PHP SDK upgrading

Pre-1.0 (`0.0.1`) releases may change candidate API until stable entries are frozen
in `api/package-surface-v1.json`.

## Spec revision

The package is v1 and has no upgrade path.

## Confirmation and tokens

- Wire `ConfirmationService` with trusted authorizer and durable `ConfirmationTokenStore` for cross-process replay protection.
- Migrate wire format per `token-replay-v1` contract; do not silently change at1 fields.

## Idempotency

- Replace process-local deduplication with `PdoPostgresIdempotencyStore` (or equivalent) before horizontal scale-out.
- Respect lease TTL bounds on acquire.

## Event store

- Move journal append to `PdoPostgresEventStore` when collision detection across writers is required.

## SQL

v1 is one schema install. See [docs/migrations.md](../docs/migrations.md). There is no upgrade or downgrade.

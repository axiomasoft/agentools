---
title: PostgreSQL
description: One schema install on PostgreSQL 18. No upgrade from an older revision.
---

# PostgreSQL

`agentools/platform-postgres` is the durable adapter. Use PostgreSQL 18. The PHP extensions are `ext-pdo` and `ext-pdo_pgsql`. The package requires `agentools/platform-core` and `agentools/sdk` at `dev-main`.

In-memory stores are for tests. They do not satisfy this package.

See also [Events](../concepts/events.md), [Installation](../getting-started/installation.md), and [Configuration](../reference/configuration.md).

## One schema install

You create the application schema. The package does not create it, and it will not install into `public`.

There is no upgrade from an older revision. Do not keep a previous schema and walk it forward. Install this revision once into an empty schema you provisioned for it.

```php
use AgenToolsPlatform\Postgres\Migrator;

$migrator = new Migrator($pdo, 'agentools');
$applied = $migrator->migrate();
```

`Migrator::migrate` applies `packages/agentools-postgres/schema/v1.sql` in one call. That call is the schema install. An identical reapply returns an empty list. It throws `MigrationException` when:

- the PDO driver is not `pgsql`
- the schema name is not a single lowercase identifier, or it is `public`, `information_schema`, or a `pg_` name
- the call joins a transaction you already opened
- the schema does not exist yet
- `schema/v1.sql` is missing or empty
- the recorded history contains a version other than `v1`, or the `v1` checksum differs

A checksum mismatch is a stop. It is not a migration ladder and it is not a repair script. Restore the database you took before the install, or install into a new schema.

`migrate` uses `pg_advisory_xact_lock` and `SET LOCAL search_path` for the duration of its own transaction. It records versions in `platform_migrations` inside that schema.

The SDK store tables are part of the same install when you use the platform schema. The standalone contracts for the three SDK adapters are `fixtures/hardening/sql/confirmation-consumed-tokens.v1.sql`, `fixtures/hardening/sql/idempotency-lease.v1.sql`, and `fixtures/hardening/sql/event-store.v1.sql`:

| Table | Adapter |
| --- | --- |
| `confirmation_consumed_tokens` | `PdoPostgresConfirmationTokenStore`, Dart `SqlConfirmationTokenStore` |
| `agentools_idempotency_leases` | `PdoPostgresIdempotencyStore`, Dart `SqlIdempotencyStore` |
| `agentools_event_streams`, `agentools_events` | `PdoPostgresEventStore`, Dart `SqlEventStore` |

Those fixture files are not inside the Composer or pub archives. Apply them from the repository checkout when you are not using `Migrator`.

`php/reference/schema/v1.sql` is the SQLite schema of the reference slice. It is not the production schema.

## Qualify the schema

`AgenToolsPlatform\Postgres\Runtime\Connection` takes the PDO and the schema name. `table($name)` returns `"schema"."name"`. Repositories call `assertIdle` and refuse to join a transaction you opened. They own their transaction.

`PdoPostgresEventStore`'s optional third argument is the same kind of schema name. It rewrites that adapter's SQL. It does not run `SET search_path` on the pooled connection.

```php
$connection = new Connection($pdo, 'agentools');
$events = new PdoPostgresEventStore($pdo, new Canonicalizer(), 'agentools');
```

Open a second PDO when a component must commit independently of the request transaction. `HostBindings` takes both a `Connection` and a `replayConnection`.

## Transactions you still own

| Call | Who commits |
| --- | --- |
| `PdoPostgresEventStore::append` | The store |
| `PdoPostgresEventStore::appendInTransaction` | You, on that same PDO. The result does not prove commit |
| Platform repositories that call `Connection::assertIdle` | The repository. Do not call them inside `DB::transaction` on that connection |
| Your business write | You |

Do external IO after the commit that recorded the intent. A crash between commit and the external system is an unknown effect. Look it up. See [Actions and idempotency](../concepts/actions-and-idempotency.md).

## Encrypted payloads

`FileEncryptedPayloadStore` needs `ext-sodium` and a key provider you trust. The Composer `suggest` is optional because the rest of the schema does not. `EncryptedPayloadStore` on `HostBindings` is the port Laravel composition expects. Your key does not go in a model request.

## What this package does not do

- It does not ship a down migration.
- It does not authenticate a role. You grant the database role yourself.
- It does not implement `HistorySource`, `DisclosureDelivery`, or `SchedulePort`. Those read and write your data. Keep them in your package, even when the rows sit in PostgreSQL.

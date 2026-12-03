# Schema install

v1 is installed as one schema. There is no upgrade and no downgrade.

PostgreSQL application tables are `packages/agentools-postgres/schema/v1.sql`.
`AgenToolsPlatform\Postgres\Migrator` applies that file once into an explicit
non-public schema and refuses to join a caller transaction. An identical
reapply is a no-op. There is no previous version to rewrite.

Shared SQL fixtures for confirmation tokens, idempotency leases, and the event
store are `fixtures/hardening/sql/*.v1.sql`. They are not a migration chain.

The reference slice uses one SQLite install, `php/reference/schema/v1.sql`.

/// SQL dialect selector for SQL-backed AgenTools L3 stores.
enum SqlDialect {
  /// SQLite 3 STRICT mode (`INSERT OR IGNORE` + `SELECT` pinned to a single
  /// `ambientTx` or `ImmediateTransactionalSqlExecutor` `BEGIN IMMEDIATE`
  /// transaction).
  sqliteStrict,

  /// PostgreSQL 19+ under `FORCE RLS` (`INSERT ... ON CONFLICT DO SELECT FOR
  /// UPDATE RETURNING`, avoiding `0 rows` and dead tuples on conflicts).
  postgres19Rls,
}

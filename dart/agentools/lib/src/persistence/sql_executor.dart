/// Asynchronous SQL port shared by the `Sql*` stores. Parameters use `@name`
/// placeholders; the runtime supplies the driver and owns the connection.
abstract interface class SqlExecutor {
  Future<SqlQueryResult> execute(String sql, Map<String, Object?> params);
}

/// Pins all queries in [body] to one transaction and rolls back on failure.
abstract interface class TransactionalSqlExecutor implements SqlExecutor {
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body);
}

/// Pins all queries in [body] to a single write-locked transaction started with
/// `BEGIN IMMEDIATE` (required for SQLite STRICT) and rolls back on failure.
abstract interface class ImmediateTransactionalSqlExecutor
    implements TransactionalSqlExecutor {
  Future<T> immediateTransaction<T>(
    Future<T> Function(SqlExecutor session) body,
  );
}

final class SqlQueryResult {
  const SqlQueryResult({required this.rows, required this.affectedRows});

  final List<Map<String, Object?>> rows;
  final int affectedRows;
}

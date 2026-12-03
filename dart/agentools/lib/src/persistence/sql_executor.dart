/// Synchronous SQL port shared by the `Sql*` stores. Parameters use `@name`
/// placeholders; the runtime supplies the driver and owns the connection.
abstract interface class SqlExecutor {
  SqlQueryResult execute(String sql, Map<String, Object?> params);
}

final class SqlQueryResult {
  const SqlQueryResult({required this.rows, required this.affectedRows});

  final List<Map<String, Object?>> rows;
  final int affectedRows;
}

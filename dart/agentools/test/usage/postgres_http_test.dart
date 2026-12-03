import 'dart:convert';
import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

class _Executor implements SqlExecutor {
  _Executor(this.connection);

  final Session connection;

  @override
  Future<SqlQueryResult> execute(
    String sql,
    Map<String, Object?> params,
  ) async {
    final result = await connection.execute(Sql.named(sql), parameters: params);
    return SqlQueryResult(
      rows: result.map((row) => row.toColumnMap()).toList(),
      affectedRows: result.affectedRows,
    );
  }
}

final class _TransactionalExecutor extends _Executor
    implements TransactionalSqlExecutor {
  _TransactionalExecutor(this.database) : super(database);

  final Connection database;

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body) =>
      database.runTx((session) => body(_Executor(session)));
}

final class _HttpTool implements ToolPort {
  _HttpTool(this.client, this.endpoint);

  final HttpClient client;
  final Uri endpoint;

  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    final request = await client.postUrl(endpoint);
    request.headers.set('Idempotency-Key', idempotencyKey);
    request.write(jsonEncode(arguments));
    final response = await request.close();
    final receipt = await response.transform(utf8.decoder).join();
    return ToolExecutionResult.success({'receipt': receipt});
  }
}

void main() {
  final url = Platform.environment['AGENTOOLS_DART_TEST_PG_URL'];
  test(
    'SQL coordinator replays a durable local HTTP tool receipt',
    () async {
      final database = await Connection.openFromUrl(url!);
      addTearDown(database.close);
      // Session-local schema disappears when this connection closes.
      await database.execute('CREATE TEMP TABLE bootstrap (id int)');
      await database.execute('SET search_path TO pg_temp');
      await database.execute(
        File(
          '../../fixtures/hardening/sql/idempotency-lease.v1.sql',
        ).readAsStringSync(),
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final keys = <String?>[];
      server.listen((request) async {
        keys.add(request.headers.value('Idempotency-Key'));
        final payload =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        request.response.write(payload['reference']);
        await request.response.close();
      });
      final policy = DeduplicationPolicy(
        retention: const Duration(days: 1),
        confirmationLifetime: Duration.zero,
        clientRetryWindow: Duration.zero,
      );
      IdempotencyCoordinator coordinator() => IdempotencyCoordinator(
        store: SqlIdempotencyStore(_Executor(database), policy),
        catalog: ToolIdempotencyCatalog({
          'reserve': ToolIdempotencyCapability.nativeKey,
        }),
        tools: _HttpTool(client, Uri.parse('http://127.0.0.1:${server.port}/')),
        canonicalizer: Canonicalizer(),
        tenantId: 'tenant',
        actionId: 'action',
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        final result = await coordinator().call('reserve', {
          'reference': 'order-1',
        }, 'at1:abcdefgh');
        expect(result.value, {'receipt': 'order-1'});
      }
      expect(keys, ['at1:abcdefgh']);

      final executor = _TransactionalExecutor(database);
      for (final name in ['event-store', 'confirmation-consumed-tokens']) {
        final ddl = File(
          '../../fixtures/hardening/sql/$name.v1.sql',
        ).readAsStringSync();
        await database.execute(ddl, queryMode: QueryMode.simple);
      }
      final store = SqlEventStore(executor);
      UncommittedEvent event(String id) => UncommittedEvent(
        eventId: id,
        kind: 'action_created',
        eventVersion: 1,
        specRevision: 'v1',
        actor: Actor(type: 'user', id: 'local'),
        timestamp: '2026-01-01T00:00:00Z',
        payload: {},
      );
      await Future.wait([
        store.append('tenant', 'a', 0, [event('event-a')]),
        store.append('tenant', 'b', 0, [event('event-b')]),
      ]);
      await expectLater(
        store.append('tenant', 'a', 0, [event('conflict')]),
        throwsA(isA<VersionConflict>()),
      );
      expect(
        (await store.load('tenant', 'a')).events.single.eventId,
        'event-a',
      );
      expect(
        (await store.load('tenant', 'b')).events.single.eventId,
        'event-b',
      );

      final tokens = SqlConfirmationTokenStore(executor);
      final now = DateTime.utc(2026);
      Future<void> present() async {
        await tokens.consume(
          tenantId: 'tenant',
          tokenId: 'token-1',
          tokenDigestHex: 'a' * 64,
          purpose: TokenPurpose.confirmation,
          expiresAt: now.add(const Duration(minutes: 5)),
          now: now,
        );
      }

      await present();
      await expectLater(present(), throwsA(isA<ConfirmationFailure>()));
    },
    skip: url == null
        ? 'Set AGENTOOLS_DART_TEST_PG_URL to run with PostgreSQL'
        : false,
  );
}

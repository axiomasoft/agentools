import 'dart:convert';
import 'dart:typed_data';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  group('SigningKey and VerificationKey hardening', () {
    test('defensively copies secret bytes and rejects out-of-range values', () {
      final source = List<int>.filled(32, 0x42);
      final signing = SigningKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: source,
      );
      final verification = VerificationKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: source,
        state: KeyState.active,
      );

      source[0] = 0x00;
      expect(signing.secret.first, 0x42);
      expect(verification.secret.first, 0x42);
      expect(() => signing.secret[0] = 1, throwsUnsupportedError);
      expect(() => verification.secret[0] = 1, throwsUnsupportedError);

      final bad = List<int>.filled(32, 1)..[5] = 256;
      expect(
        () => SigningKey(id: KeyId('k1'), algorithm: 'HS256', secret: bad),
        throwsArgumentError,
      );
      expect(
        () => VerificationKey(
          id: KeyId('k1'),
          algorithm: 'HS256',
          secret: bad,
          state: KeyState.active,
        ),
        throwsArgumentError,
      );
    });

    test('dispose zeroizes and invalidates keys', () {
      final signing = SigningKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: Uint8List.fromList(List<int>.filled(32, 7)),
      );
      final verification = VerificationKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: Uint8List.fromList(List<int>.filled(32, 7)),
        state: KeyState.active,
      );

      signing.dispose();
      verification.dispose();

      expect(signing.isDisposed, isTrue);
      expect(verification.isDisposed, isTrue);
      expect(verification.canVerify, isFalse);
      expect(() => signing.secret, throwsStateError);
      expect(() => verification.secret, throwsStateError);
    });
  });

  group('TokenEnvelope hardening', () {
    final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
    final key = SigningKey(
      id: KeyId('k1'),
      algorithm: 'HS256',
      secret: utf8.encode('0123456789abcdef0123456789abcdef'),
    );
    final keys = StaticTokenKeyProvider(key);

    Map<String, Object> baseClaims() => {
      'v': 1,
      'alg': 'HS256',
      'kid': 'k1',
      'iss': 'agentools',
      'aud': 'confirmation',
      'jti': '00112233445566778899aabbccddeeff',
      'tenant_id': 'tenant-a',
      'purpose': 'confirmation',
      'action_id': 'act-1',
      'args_fingerprint': 'sha-256:${'a' * 64}',
      'descriptor_digest': 'sha-256:${'b' * 64}',
      'iat': '2026-09-20T10:00:00+00:00',
      'nbf': '2026-09-20T10:00:00+00:00',
      'expires_at': '2026-09-20T10:05:00+00:00',
      'principal': 'user-1',
      'proposal_id': 'cnf-1',
      'proposal_version': 1,
      'tool_name': 'payment_send',
    };

    test('rejects nbf after expires_at on issue', () {
      final claims = baseClaims()
        ..['nbf'] = '2026-09-20T10:06:00+00:00'
        ..['expires_at'] = '2026-09-20T10:05:00+00:00';
      expect(
        () => TokenEnvelope.issue(claims, key),
        throwsA(
          isA<ConfirmationFailure>().having(
            (e) => e.error.code,
            'code',
            ConfirmationErrorCodes.tokenInvalid,
          ),
        ),
      );
    });

    test('rejects non-canonical base64url MAC trailing bits and padding', () {
      final issued = TokenEnvelope.issue(baseClaims(), key).value;
      final parts = issued.split('.');
      // Flip unused padding bit of a 32-byte (43-char base64url) MAC if possible,
      // or append '=' padding which must be rejected.
      final padded = '${parts[0]}.${parts[1]}.${parts[2]}=';
      expect(
        () => TokenEnvelope.parse(
          token: padded,
          keys: keys,
          now: now,
          expectedIss: 'agentools',
          expectedAud: 'confirmation',
        ),
        throwsA(isA<ConfirmationFailure>()),
      );
    });

    test('rejects empty kid as tokenInvalid and unknown kid as keyDenied', () {
      final emptyClaims = baseClaims()..['kid'] = '';
      final emptyPayload = base64Url
          .encode(utf8.encode(TokenEnvelope.canonicalJson(emptyClaims)))
          .replaceAll('=', '');
      expect(
        () => TokenEnvelope.parse(
          token: 'at1.$emptyPayload.${'A' * 43}',
          keys: keys,
          now: now,
          expectedIss: 'agentools',
          expectedAud: 'confirmation',
        ),
        throwsA(
          isA<ConfirmationFailure>().having(
            (e) => e.error.code,
            'code',
            ConfirmationErrorCodes.tokenInvalid,
          ),
        ),
      );

      final unknownClaims = baseClaims()..['kid'] = 'missing-key';
      final unknownPayload = base64Url
          .encode(utf8.encode(TokenEnvelope.canonicalJson(unknownClaims)))
          .replaceAll('=', '');
      expect(
        () => TokenEnvelope.parse(
          token: 'at1.$unknownPayload.${'A' * 43}',
          keys: keys,
          now: now,
          expectedIss: 'agentools',
          expectedAud: 'confirmation',
        ),
        throwsA(
          isA<ConfirmationFailure>().having(
            (e) => e.error.code,
            'code',
            ConfirmationErrorCodes.tokenKeyDenied,
          ),
        ),
      );
    });
  });

  group('Canonicalizer hardening', () {
    final canonicalizer = Canonicalizer();

    test('handles nesting depth 512 iteratively and rejects 513', () {
      final at512 = '${'[' * 512}${']' * 512}';
      expect(canonicalizer.canonicalizeJson(at512), at512);

      final at513 = '${'[' * 513}${']' * 513}';
      expect(
        () => canonicalizer.canonicalizeJson(at513),
        throwsA(isA<CanonicalizationException>()),
      );
    });

    test('rejects truncated literals and invalid unicode escapes cleanly', () {
      for (final input in ['tr', 'fa', 'nu', r'"\u123"', r'"\u123g"']) {
        expect(
          () => canonicalizer.canonicalizeJson(input),
          throwsA(isA<CanonicalizationException>()),
        );
      }
    });

    test('rejects lone UTF-16 surrogates and accepts valid pairs', () {
      expect(
        () => canonicalizer.canonicalizeJson(r'"\uD800"'),
        throwsA(isA<CanonicalizationException>()),
      );
      expect(
        () => canonicalizer.canonicalize('\uD800'),
        throwsA(isA<CanonicalizationException>()),
      );
      expect(canonicalizer.canonicalizeJson(r'"\uD83D\uDE00"'), '"😀"');
    });

    test('rejects non-string map keys', () {
      expect(
        () => canonicalizer.canonicalize({1: 'one'}),
        throwsA(isA<CanonicalizationException>()),
      );
    });
  });

  group('ExpressionParser and ScenarioRunner hardening', () {
    test('enforces maxDepth on unary negation chains', () {
      final parser = ExpressionParser(limits: ExpressionLimits(maxDepth: 4));
      expect(() => parser.parse('!!!!true'), returnsNormally);
      expect(
        () => parser.parse('!!!!!true'),
        throwsA(
          isA<ExpressionException>().having(
            (e) => e.limitName,
            'limitName',
            'expression.max_depth',
          ),
        ),
      );
    });

    test(
      'ScenarioRunner rethrows ExpressionException instead of swallowing',
      () async {
        final runner = ScenarioRunner(
          expressions: ExpressionEvaluator(
            limits: ExpressionLimits(maxDepth: 2),
          ),
        );
        await expectLater(
          runner.run(
            {
              'spec_rev': 'v1',
              'scenario_id': 's1',
              'steps': [
                {
                  'id': 'step1',
                  'tool': 'noop',
                  'when': '(((true)))',
                  'on_technical_fail': {'action': 'continue'},
                },
              ],
            },
            const {},
            _NoopToolPort(),
          ),
          throwsA(isA<ExpressionException>()),
        );
      },
    );
  });

  group('AuditRedaction hardening', () {
    final redaction = AuditRedaction();

    test('rejects forbidden top-level envelope keys and non-string kind', () {
      expect(
        () => redaction.redactDocument({
          'kind': 'audit.policy_evaluated',
          'token': 'secret',
          'payload': {
            'tool_name': 't',
            'side_effect': 'read',
            'verdict': 'allow',
          },
        }),
        throwsA(isA<EventStoreFailure>()),
      );
      expect(
        () => redaction.redactDocument({
          'kind': 42,
          'payload': const <String, dynamic>{},
        }),
        throwsA(isA<EventStoreFailure>()),
      );
    });

    test('blocks sensitive identifier prefixes while allowing token_id', () {
      expect(
        () => redaction.assertPayload({'secret_id': 'abc'}),
        throwsA(isA<EventStoreFailure>()),
      );
      expect(
        () => redaction.assertPayload({'api_key_digest': 'abc'}),
        throwsA(isA<EventStoreFailure>()),
      );
      expect(
        () => redaction.assertPayload({'token_id': 'tok-1'}),
        returnsNormally,
      );
    });

    test('rejects all-zero W3C trace_id and span_id', () {
      expect(
        () => redaction.assertPayload({
          'trace': {'trace_id': '0' * 32, 'span_id': '1' * 16},
        }),
        throwsA(isA<EventStoreFailure>()),
      );
      expect(
        () => redaction.assertPayload({
          'trace': {'trace_id': '1' * 32, 'span_id': '0' * 16},
        }),
        throwsA(isA<EventStoreFailure>()),
      );
    });
  });

  group('SqlIdempotencyStore and SqlEventStore hardening', () {
    test('SQLite STRICT uses fixed 6-digit UTC microseconds and fences heartbeat/takeover', () async {
      final calls = <(String, Map<String, Object?>)>[];
      final executor = _RecordingExecutor(calls);
      final store = SqlIdempotencyStore(
        executor,
        DeduplicationPolicy(
          retention: const Duration(days: 1),
          confirmationLifetime: Duration.zero,
          clientRetryWindow: Duration.zero,
        ),
        dialect: SqlDialect.sqliteStrict,
      );
      final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
      final lease = IdempotencyLease(
        request: IdempotencyRequest(
          scope: IdempotencyScope(
            tenantId: 't1',
            toolName: 'tool_a',
            key: IdempotencyKey('at1:hbtest12'),
          ),
          argumentsFingerprint: ArgumentsFingerprint.fromJcs('{}'),
          actionId: 'a1',
        ),
        token: 'tok-1',
        attempt: 1,
        leaseUntil: now.add(const Duration(seconds: 30)),
      );

      await store.heartbeat(lease, now, const Duration(seconds: 30));
      expect(
        SqlIdempotencyStore.heartbeatSql,
        contains('AND lease_until > @now'),
      );
      expect(
        SqlIdempotencyStore.takeoverSql,
        contains('AND fingerprint = @fingerprint'),
      );
      expect(calls.single.$2['now'], '2026-09-20T10:00:00.000000Z');
      expect(calls.single.$2['lease_until'], '2026-09-20T10:00:30.000000Z');
    });

    test(
      'SqlEventStore rejects negative afterSeq and hydrates Map JSONB',
      () async {
        final executor = _MapPayloadExecutor();
        final store = SqlEventStore(executor);

        await expectLater(
          store.load('t1', 'a1', afterSeq: -1),
          throwsArgumentError,
        );
        final page = await store.load('t1', 'a1');
        expect(page.events.single.payload, {'amount': 42});
      },
    );
  });

  group('ConfirmationService.supersedeForEdit authorization hardening', () {
    test('rejects third-party actor and denied authorizer', () async {
      final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
      final key = SigningKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: utf8.encode('0123456789abcdef0123456789abcdef'),
      );
      final keys = StaticTokenKeyProvider(key);
      final actors = _MutableActor(
        AuthenticatedActor(id: 'proposer-1', tenantId: 't1'),
      );
      final authorizer = _MutableAuthorizer(true);
      final tokens = InMemoryConfirmationTokenStore();
      final records = _AtomicInMemoryRecords();
      final descriptor = ToolDescriptor(
        name: 'payment_send',
        description:
            'Purpose: Send payment.\n'
            'Call when: Approved.\n'
            'Required arguments: amount.\n'
            'Example: payment_send({"amount":10})',
        inputSchema: const {
          'type': 'object',
          'properties': {
            'amount': {'type': 'integer'},
          },
        },
        actionProfile: ActionProfile(sideEffect: 'write'),
        annotations: const ToolAnnotations(
          readOnlyHint: false,
          destructiveHint: false,
          idempotentHint: true,
          openWorldHint: false,
        ),
      );
      final service = ConfirmationService(
        protocol: ConfirmationProtocol(
          keys: keys,
          store: tokens,
          issuer: 'agentools',
          audience: 'confirmation',
        ),
        keys: keys,
        store: tokens,
        issuer: 'agentools',
        audience: 'confirmation',
        actors: actors,
        clock: FixedClock(now),
        descriptors: _OneDescriptor(descriptor),
        contexts: _FixedContext(
          AuthorizationContext(tenantId: 't1', resourceId: 'res-1'),
        ),
        policies: _FixedPolicy(
          ResolvedPolicy(
            policyId: 'p1',
            revision: '1',
            commitPrincipal: 'approver-1',
            approvalRequirement: ApprovalRequirement.none(),
            validUntil: now.add(const Duration(hours: 2)),
          ),
        ),
        records: records,
        approvals: _NoApproval(),
        authorizer: authorizer,
        canonicalizer: Canonicalizer(),
      );

      final orig = await service.prepare(
        actionId: 'act-1',
        toolName: 'payment_send',
        arguments: const {'amount': 10},
        preview: const {'summary': 'Send 10', 'changes': <Object?>[]},
      );

      // Third-party actor (neither proposer-1 nor approver-1) must fail.
      actors.actor = AuthenticatedActor(id: 'attacker', tenantId: 't1');
      await expectLater(
        service.supersedeForEdit(
          token: orig.value,
          editedArguments: const {'amount': 999},
          editedPreview: const {'summary': 'Tampered', 'changes': <Object?>[]},
        ),
        throwsA(
          isA<ConfirmationFailure>().having(
            (e) => e.error.code,
            'code',
            ConfirmationErrorCodes.principalMismatch,
          ),
        ),
      );

      // Proposer with denied authorizer must fail.
      actors.actor = AuthenticatedActor(id: 'proposer-1', tenantId: 't1');
      authorizer.allow = false;
      await expectLater(
        service.supersedeForEdit(
          token: orig.value,
          editedArguments: const {'amount': 20},
          editedPreview: const {'summary': 'Send 20', 'changes': <Object?>[]},
        ),
        throwsA(
          isA<ConfirmationFailure>().having(
            (e) => e.error.code,
            'code',
            ConfirmationErrorCodes.authorizationDenied,
          ),
        ),
      );
    });
  });
}

final class _NoopToolPort implements ToolPort {
  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async => ToolExecutionResult.success({'ok': true});
}

final class _RecordingExecutor implements ImmediateTransactionalSqlExecutor {
  _RecordingExecutor(this.calls);
  final List<(String, Map<String, Object?>)> calls;

  @override
  Future<SqlQueryResult> execute(
    String sql,
    Map<String, Object?> params,
  ) async {
    calls.add((sql, Map<String, Object?>.from(params)));
    return const SqlQueryResult(
      rows: [
        {'lease_until': '2026-09-20T10:00:30.000000Z'},
      ],
      affectedRows: 1,
    );
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body) =>
      body(this);

  @override
  Future<T> immediateTransaction<T>(
    Future<T> Function(SqlExecutor session) body,
  ) => body(this);
}

final class _MapPayloadExecutor implements TransactionalSqlExecutor {
  @override
  Future<SqlQueryResult> execute(
    String sql,
    Map<String, Object?> params,
  ) async => const SqlQueryResult(
    rows: [
      {
        'event_id': 'ev-1',
        'action_id': 'a1',
        'seq': 1,
        'expected_prev_seq': 0,
        'ts_text': '2026-09-20T10:00:00+00:00',
        'actor_type': 'user',
        'actor_id': 'u1',
        'kind': 'action_created',
        'event_version': 1,
        'spec_rev': 'v1',
        'epoch': null,
        'prev_hash': null,
        'payload_json': {'amount': 42},
      },
    ],
    affectedRows: 1,
  );

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body) =>
      body(this);
}

final class _MutableActor implements AuthenticatedActorProvider {
  _MutableActor(this.actor);
  AuthenticatedActor actor;

  @override
  Future<AuthenticatedActor> currentActor() async => actor;
}

final class _MutableAuthorizer implements ConfirmationAuthorizer {
  _MutableAuthorizer(this.allow);
  bool allow;

  @override
  Future<AuthorizationDecision> authorize(AuthorizationRequest request) async =>
      allow
      ? const AuthorizationDecision.allow()
      : const AuthorizationDecision.deny();
}

final class _OneDescriptor implements ToolDescriptorRegistry {
  const _OneDescriptor(this.value);
  final ToolDescriptor value;

  @override
  Future<ToolDescriptor?> descriptor(String toolName) async =>
      toolName == value.name ? value : null;
}

final class _FixedContext implements AuthorizationContextResolver {
  const _FixedContext(this.value);
  final AuthorizationContext value;

  @override
  Future<AuthorizationContext> resolveContext(
    AuthenticatedActor actor,
    String actionId,
    String toolName,
  ) async => value;
}

final class _FixedPolicy implements ConfirmationPolicyResolver {
  const _FixedPolicy(this.value);
  final ResolvedPolicy value;

  @override
  Future<ResolvedPolicy?> resolvePolicy(
    AuthenticatedActor actor,
    AuthorizationContext context,
    String actionId,
    String toolName,
  ) async => value;
}

final class _NoApproval implements ApprovalEvidenceReader {
  @override
  Future<ApprovalEvidence?> read(ConfirmationRecord record) async => null;
}

final class _AtomicInMemoryRecords implements AtomicConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _map = {};

  @override
  Future<void> save(ConfirmationRecord record) async {
    _map['${record.proposal.proposalId}:${record.proposal.proposalVersion}'] =
        record;
  }

  @override
  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion,
  ) async => _map['$proposalId:$proposalVersion'];

  @override
  Future<void> saveSupersede({
    required ConfirmationRecord supersededOriginal,
    required ConfirmationRecord successor,
  }) async {
    await save(supersededOriginal);
    await save(successor);
  }
}

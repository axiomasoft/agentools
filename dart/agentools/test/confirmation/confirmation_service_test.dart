import 'dart:convert';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  test('passes a bare SHA-256 hex digest to the durable token store', () async {
    final harness = _Harness();
    final token = await harness.prepare();
    await harness.service.commit(
      token: token.value,
      arguments: _Harness.arguments,
    );

    expect(
      harness.tokenStore.lastDigestHex,
      matches(RegExp(r'^[0-9a-f]{64}$')),
    );
    expect(
      harness.records.proposalIds.single,
      matches(RegExp(r'^cnf-[0-9a-f]{32}$')),
    );
    expect(harness.tokenStore.outcomes, [TokenConsumeOutcome.authorized]);
  });

  test('records authorization_denied when the authorizer refuses', () async {
    final harness = _Harness(authorizer: _DenyAuthorizer());
    final token = await harness.prepare();

    await expectLater(
      harness.service.commit(token: token.value, arguments: _Harness.arguments),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [
      TokenConsumeOutcome.authorizationDenied,
    ]);
  });

  test('records policy_denied when the commit policy is gone', () async {
    final harness = _Harness();
    final token = await harness.prepare();
    harness.policies.value = null;

    await expectLater(
      harness.service.commit(token: token.value, arguments: _Harness.arguments),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [TokenConsumeOutcome.policyDenied]);
  });

  test('records policy_denied when the policy changed since prepare', () async {
    final harness = _Harness();
    final token = await harness.prepare();
    harness.policies.value = harness.policy(revision: '2');

    await expectLater(
      harness.service.commit(token: token.value, arguments: _Harness.arguments),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [TokenConsumeOutcome.policyDenied]);
  });

  test('leaves the token presented on other commit failures', () async {
    final harness = _Harness();
    final token = await harness.prepare();
    harness.actors.actor = AuthenticatedActor(
      id: 'someone-else',
      tenantId: 'tenant-a',
    );

    await expectLater(
      harness.service.commit(token: token.value, arguments: _Harness.arguments),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.principalMismatch,
        ),
      ),
    );
    expect(harness.tokenStore.outcomes, isEmpty);
  });
}

final class _Harness {
  _Harness({ConfirmationAuthorizer? authorizer}) {
    final keys = StaticTokenKeyProvider(
      SigningKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: utf8.encode('s' * 32),
      ),
    );
    final context = AuthorizationContext(
      tenantId: actor.tenantId,
      resourceId: 'payment-1',
    );
    policies.value = policy();
    final protocol = ConfirmationProtocol(
      keys: keys,
      store: tokenStore,
      issuer: 'agentools',
      audience: 'confirmation',
    );
    service = ConfirmationService(
      protocol: protocol,
      keys: keys,
      store: tokenStore,
      issuer: 'agentools',
      audience: 'confirmation',
      actors: actors,
      clock: FixedClock(now),
      descriptors: _DescriptorRegistry(descriptor),
      contexts: _ContextResolver(context),
      policies: policies,
      records: records,
      approvals: _NoApprovals(),
      authorizer: authorizer ?? _AllowAuthorizer(),
      canonicalizer: Canonicalizer(),
    );
  }

  static const arguments = {'amount_minor': 12500};

  final now = DateTime.parse('2026-09-20T10:00:00Z');
  final actor = AuthenticatedActor(id: 'approver-1', tenantId: 'tenant-a');
  late final actors = _ActorProvider(actor);
  final tokenStore = _RecordingTokenStore();
  final records = _RecordStore();
  final policies = _PolicyResolver();
  final descriptor = ToolDescriptor(
    name: 'fina_payment_send',
    description:
        'Purpose: Send a payment.\n'
        'Call when: A payment is approved.\n'
        'Required arguments: amount_minor\n'
        'Example: fina_payment_send({"amount_minor":12500})',
    inputSchema: const {
      'type': 'object',
      'properties': {
        'amount_minor': {'type': 'integer'},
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
  late final ConfirmationService service;

  ResolvedPolicy policy({String revision = '1'}) {
    return ResolvedPolicy(
      policyId: 'payments',
      revision: revision,
      commitPrincipal: actor.id,
      approvalRequirement: ApprovalRequirement.none(),
      validUntil: now.add(const Duration(hours: 2)),
    );
  }

  Future<ConfirmationToken> prepare() async => await service.prepare(
    actionId: 'action-1',
    toolName: descriptor.name,
    arguments: arguments,
    preview: const {'summary': 'Send payment', 'changes': <Object?>[]},
  );
}

final class _RecordingTokenStore implements ConfirmationTokenStore {
  final InMemoryConfirmationTokenStore _delegate =
      InMemoryConfirmationTokenStore();
  String? lastDigestHex;
  final List<TokenConsumeOutcome> outcomes = [];

  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) async {
    lastDigestHex = tokenDigestHex;
    return await _delegate.consume(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      expiresAt: expiresAt,
      now: now,
      ambientTx: ambientTx,
    );
  }

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) async {
    outcomes.add(outcome);
    await _delegate.refineOutcome(
      tenantId: tenantId,
      tokenId: tokenId,
      outcome: outcome,
      ambientTx: ambientTx,
    );
  }

  @override
  Future<void> supersede({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required String supersededByTokenId,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) async {
    await _delegate.supersede(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      supersededByTokenId: supersededByTokenId,
      expiresAt: expiresAt,
      now: now,
      ambientTx: ambientTx,
    );
  }

  @override
  Future<int> cleanup({
    required DateTime now,
    required Duration retention,
  }) async => await _delegate.cleanup(now: now, retention: retention);
}

final class _ActorProvider implements AuthenticatedActorProvider {
  _ActorProvider(this.actor);

  AuthenticatedActor actor;

  @override
  Future<AuthenticatedActor> currentActor() async => actor;
}

final class _DescriptorRegistry implements ToolDescriptorRegistry {
  const _DescriptorRegistry(this.value);

  final ToolDescriptor value;

  @override
  Future<ToolDescriptor?> descriptor(String toolName) async =>
      toolName == value.name ? value : null;
}

final class _ContextResolver implements AuthorizationContextResolver {
  const _ContextResolver(this.value);

  final AuthorizationContext value;

  @override
  Future<AuthorizationContext> resolveContext(
    AuthenticatedActor actor,
    String actionId,
    String toolName,
  ) async => value;
}

final class _PolicyResolver implements ConfirmationPolicyResolver {
  ResolvedPolicy? value;

  @override
  Future<ResolvedPolicy?> resolvePolicy(
    AuthenticatedActor actor,
    AuthorizationContext context,
    String actionId,
    String toolName,
  ) async => value;
}

final class _RecordStore implements ConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _records = {};

  Iterable<String> get proposalIds =>
      _records.values.map((record) => record.proposal.proposalId);

  @override
  Future<void> save(ConfirmationRecord record, {SqlExecutor? ambientTx}) async {
    _records['${record.proposal.proposalId}:${record.proposal.proposalVersion}'] =
        record;
  }

  @override
  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion, {
    SqlExecutor? ambientTx,
  }) async => _records['$proposalId:$proposalVersion'];
}

final class _NoApprovals implements ApprovalEvidenceReader {
  @override
  Future<ApprovalEvidence?> read(ConfirmationRecord record) async => null;
}

final class _AllowAuthorizer implements ConfirmationAuthorizer {
  @override
  Future<AuthorizationDecision> authorize(AuthorizationRequest request) async =>
      const AuthorizationDecision.allow();
}

final class _DenyAuthorizer implements ConfirmationAuthorizer {
  @override
  Future<AuthorizationDecision> authorize(AuthorizationRequest request) async =>
      const AuthorizationDecision.deny();
}

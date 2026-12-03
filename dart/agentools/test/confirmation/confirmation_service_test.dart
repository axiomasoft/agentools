import 'dart:convert';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  test('passes a bare SHA-256 hex digest to the durable token store', () {
    final harness = _Harness();
    final token = harness.prepare();
    harness.service.commit(token: token.value, arguments: _Harness.arguments);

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

  test('records authorization_denied when the authorizer refuses', () {
    final harness = _Harness(authorizer: _DenyAuthorizer());
    final token = harness.prepare();

    expect(
      () => harness.service.commit(
        token: token.value,
        arguments: _Harness.arguments,
      ),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [
      TokenConsumeOutcome.authorizationDenied,
    ]);
  });

  test('records policy_denied when the commit policy is gone', () {
    final harness = _Harness();
    final token = harness.prepare();
    harness.policies.value = null;

    expect(
      () => harness.service.commit(
        token: token.value,
        arguments: _Harness.arguments,
      ),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [TokenConsumeOutcome.policyDenied]);
  });

  test('records policy_denied when the policy changed since prepare', () {
    final harness = _Harness();
    final token = harness.prepare();
    harness.policies.value = harness.policy(revision: '2');

    expect(
      () => harness.service.commit(
        token: token.value,
        arguments: _Harness.arguments,
      ),
      throwsA(isA<ConfirmationFailure>()),
    );
    expect(harness.tokenStore.outcomes, [TokenConsumeOutcome.policyDenied]);
  });

  test('leaves the token presented on other commit failures', () {
    final harness = _Harness();
    final token = harness.prepare();
    harness.actors.actor = AuthenticatedActor(
      id: 'someone-else',
      tenantId: 'tenant-a',
    );

    expect(
      () => harness.service.commit(
        token: token.value,
        arguments: _Harness.arguments,
      ),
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

  ConfirmationToken prepare() => service.prepare(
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
  TokenConsumeAdmission consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
  }) {
    lastDigestHex = tokenDigestHex;
    return _delegate.consume(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      expiresAt: expiresAt,
      now: now,
    );
  }

  @override
  void refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
  }) {
    outcomes.add(outcome);
    _delegate.refineOutcome(
      tenantId: tenantId,
      tokenId: tokenId,
      outcome: outcome,
    );
  }

  @override
  int cleanup({required DateTime now, required Duration retention}) =>
      _delegate.cleanup(now: now, retention: retention);
}

final class _ActorProvider implements AuthenticatedActorProvider {
  _ActorProvider(this.actor);

  AuthenticatedActor actor;

  @override
  AuthenticatedActor currentActor() => actor;
}

final class _DescriptorRegistry implements ToolDescriptorRegistry {
  const _DescriptorRegistry(this.value);

  final ToolDescriptor value;

  @override
  ToolDescriptor? descriptor(String toolName) =>
      toolName == value.name ? value : null;
}

final class _ContextResolver implements AuthorizationContextResolver {
  const _ContextResolver(this.value);

  final AuthorizationContext value;

  @override
  AuthorizationContext resolveContext(
    AuthenticatedActor actor,
    String actionId,
    String toolName,
  ) => value;
}

final class _PolicyResolver implements ConfirmationPolicyResolver {
  ResolvedPolicy? value;

  @override
  ResolvedPolicy? resolvePolicy(
    AuthenticatedActor actor,
    AuthorizationContext context,
    String actionId,
    String toolName,
  ) => value;
}

final class _RecordStore implements ConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _records = {};

  Iterable<String> get proposalIds =>
      _records.values.map((record) => record.proposal.proposalId);

  @override
  void save(ConfirmationRecord record) {
    _records['${record.proposal.proposalId}:${record.proposal.proposalVersion}'] =
        record;
  }

  @override
  ConfirmationRecord? record(String proposalId, int proposalVersion) =>
      _records['$proposalId:$proposalVersion'];
}

final class _NoApprovals implements ApprovalEvidenceReader {
  @override
  ApprovalEvidence? read(ConfirmationRecord record) => null;
}

final class _AllowAuthorizer implements ConfirmationAuthorizer {
  @override
  AuthorizationDecision authorize(AuthorizationRequest request) =>
      const AuthorizationDecision.allow();
}

final class _DenyAuthorizer implements ConfirmationAuthorizer {
  @override
  AuthorizationDecision authorize(AuthorizationRequest request) =>
      const AuthorizationDecision.deny();
}

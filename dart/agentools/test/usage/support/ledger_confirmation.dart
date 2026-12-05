import 'dart:convert';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';

/// In-memory confirmation bench an integrator can stand up without a database.
final class LedgerConfirmation {
  LedgerConfirmation() {
    final keys = StaticTokenKeyProvider(
      SigningKey(
        id: KeyId('k1'),
        algorithm: 'HS256',
        secret: utf8.encode('s' * 32),
      ),
    );
    final store = InMemoryConfirmationTokenStore();
    service = ConfirmationService(
      protocol: ConfirmationProtocol(
        keys: keys,
        store: store,
        issuer: issuer,
        audience: audience,
      ),
      keys: keys,
      store: store,
      issuer: issuer,
      audience: audience,
      actors: actors,
      clock: FixedClock(now),
      descriptors: _DescriptorRegistry(_descriptor),
      contexts: _ContextResolver(this),
      policies: _PolicyResolver(_policy),
      records: _RecordStore(),
      approvals: approvals,
      authorizer: authorizer,
      canonicalizer: Canonicalizer(),
    );
  }

  static const tenantId = 'tenant-a';
  static const commitPrincipal = 'operator-1';
  static const toolName = 'ledger_entry_post';
  static const issuer = 'agentools';
  static const audience = 'confirmation';
  static const arguments = {'amount_minor': 100};
  static final now = DateTime.parse('2026-09-20T10:00:00Z');

  final actors = _Actors(
    AuthenticatedActor(id: commitPrincipal, tenantId: tenantId),
  );
  final approvals = _Approvals();
  final authorizer = _Authorizer();
  late final ConfirmationService service;

  /// When false, context is fixed to [foreignTenant] instead of the actor.
  var followActorTenant = true;
  String foreignTenant = 'tenant-b';

  static final _policy = ResolvedPolicy(
    policyId: 'ledger-write',
    revision: '1',
    commitPrincipal: commitPrincipal,
    approvalRequirement: ApprovalRequirement(
      mode: ApprovalMode.quorum,
      quorum: 1,
      separateFromProposer: true,
    ),
    validUntil: now.add(const Duration(hours: 2)),
  );

  static final _descriptor = ToolDescriptor(
    name: toolName,
    description:
        'Purpose: Post a ledger entry.\n'
        'Call when: The entry is ready to commit.\n'
        'Required arguments: amount_minor\n'
        'Example: ledger_entry_post({"amount_minor":100})',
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

  Future<ConfirmationToken> prepare({String actionId = 'action-1'}) async {
    return await service.prepare(
      actionId: actionId,
      toolName: toolName,
      arguments: arguments,
      preview: const {'summary': 'Post ledger entry', 'changes': <Object?>[]},
    );
  }

  Future<ConfirmationToken> commit(
    ConfirmationToken token, {
    Object? arguments = LedgerConfirmation.arguments,
  }) async {
    return await service.commit(token: token.value, arguments: arguments);
  }
}

final class _Actors implements AuthenticatedActorProvider {
  _Actors(this.actor);

  AuthenticatedActor actor;

  @override
  Future<AuthenticatedActor> currentActor() async => actor;
}

final class _Approvals implements ApprovalEvidenceReader {
  var granted = false;

  @override
  Future<ApprovalEvidence?> read(ConfirmationRecord record) async {
    if (!granted) {
      return null;
    }
    final proposal = record.proposal;
    return ApprovalEvidence(
      tenantId: record.tenantId,
      proposalId: proposal.proposalId,
      proposalVersion: proposal.proposalVersion,
      actionId: proposal.actionId,
      toolName: proposal.toolName,
      argsFingerprint: proposal.argsFingerprint,
      descriptorDigest: proposal.descriptorDigest,
      policyId: record.policy.policyId,
      policyRevision: record.policy.revision,
      requirement: record.policy.approvalRequirement,
      proposerId: proposal.proposerId,
      commitPrincipal: record.policy.commitPrincipal,
      approverIds: const ['reviewer-1'],
      expiresAt: proposal.expiresAt,
    );
  }
}

final class _Authorizer implements ConfirmationAuthorizer {
  var allowed = true;

  @override
  Future<AuthorizationDecision> authorize(AuthorizationRequest request) async {
    return allowed
        ? const AuthorizationDecision.allow()
        : const AuthorizationDecision.deny();
  }
}

final class _DescriptorRegistry implements ToolDescriptorRegistry {
  const _DescriptorRegistry(this.value);

  final ToolDescriptor value;

  @override
  Future<ToolDescriptor?> descriptor(String toolName) async =>
      toolName == value.name ? value : null;
}

final class _ContextResolver implements AuthorizationContextResolver {
  const _ContextResolver(this.bench);

  final LedgerConfirmation bench;

  @override
  Future<AuthorizationContext> resolveContext(
    AuthenticatedActor actor,
    String actionId,
    String toolName,
  ) async {
    return AuthorizationContext(
      tenantId: bench.followActorTenant ? actor.tenantId : bench.foreignTenant,
      resourceId: 'ledger-1',
    );
  }
}

final class _PolicyResolver implements ConfirmationPolicyResolver {
  const _PolicyResolver(this.policy);

  final ResolvedPolicy policy;

  @override
  Future<ResolvedPolicy?> resolvePolicy(
    AuthenticatedActor actor,
    AuthorizationContext context,
    String actionId,
    String toolName,
  ) async => policy;
}

final class _RecordStore implements ConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _records = {};

  @override
  Future<void> save(ConfirmationRecord record, {SqlExecutor? ambientTx}) async {
    final proposal = record.proposal;
    _records['${proposal.proposalId}:${proposal.proposalVersion}'] = record;
  }

  @override
  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion, {
    SqlExecutor? ambientTx,
  }) async => _records['$proposalId:$proposalVersion'];
}

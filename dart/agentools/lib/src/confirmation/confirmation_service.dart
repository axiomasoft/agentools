import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../contracts/approval_evidence_reader.dart';
import '../contracts/authenticated_actor_provider.dart';
import '../contracts/authorization_context_resolver.dart';
import '../contracts/clock.dart';
import '../contracts/confirmation_authorizer.dart';
import '../contracts/confirmation_policy_resolver.dart';
import '../contracts/confirmation_record_store.dart';
import '../contracts/confirmation_token_store.dart';
import '../contracts/tool_descriptor_registry.dart';
import '../idempotency/arguments_fingerprint.dart';
import '../idempotency/sql_idempotency_store.dart';
import '../persistence/sql_executor.dart';
import '../schema/canonicalizer.dart';
import '../tool/descriptor_digest.dart';
import '../tool/descriptor_drift.dart';
import 'approval_evidence.dart';
import 'approval_requirement.dart';
import 'authorization_request.dart';
import 'confirmation_error_codes.dart';
import 'confirmation_failure.dart';
import 'confirmation_protocol.dart';
import 'confirmation_record.dart';
import 'confirmation_token.dart';
import 'in_memory_confirmation_token_store.dart';
import 'proposal.dart';
import 'proposal_state.dart';
import 'sql_confirmation_token_store.dart';
import 'token_envelope.dart';
import 'token_key_provider.dart';
import 'token_consume_outcome.dart';
import 'token_purpose.dart';

/// Optional extension for [ConfirmationRecordStore] implementations that
/// participate in an external [SqlExecutor] ambient transaction.
abstract interface class TransactionalConfirmationRecordStore
    implements ConfirmationRecordStore {
  Future<void> saveInTx(ConfirmationRecord record, SqlExecutor ambientTx);

  Future<ConfirmationRecord?> recordInTx(
    String proposalId,
    int proposalVersion,
    SqlExecutor ambientTx,
  );
}

/// Optional extension for non-SQL [ConfirmationRecordStore] implementations
/// that persist the superseded original record and successor record as a single
/// all-or-nothing transition.
abstract interface class AtomicConfirmationRecordStore
    implements ConfirmationRecordStore {
  /// Atomically persists both [supersededOriginal] and [successor], or throws
  /// without modifying stored records.
  Future<void> saveSupersede({
    required ConfirmationRecord supersededOriginal,
    required ConfirmationRecord successor,
  });
}

/// Supported confirmation boundary.
final class ConfirmationService {
  ConfirmationService({
    required this._protocol,
    required this._keys,
    required this._store,
    required String issuer,
    required String audience,
    required this._actors,
    required this._clock,
    required this._descriptors,
    required this._contexts,
    required this._policies,
    required this._records,
    required this._approvals,
    required this._authorizer,
    required this._canonicalizer,
    this._transactionExecutor,
  }) : _issuer = issuer,
       _audience = audience {
    if (issuer.isEmpty || audience.isEmpty) {
      throw ArgumentError('Issuer and audience are required.');
    }
  }

  final ConfirmationProtocol _protocol;
  final TokenKeyProvider _keys;
  final ConfirmationTokenStore _store;
  final String _issuer;
  final String _audience;
  final AuthenticatedActorProvider _actors;
  final Clock _clock;
  final ToolDescriptorRegistry _descriptors;
  final AuthorizationContextResolver _contexts;
  final ConfirmationPolicyResolver _policies;
  final ConfirmationRecordStore _records;
  final ApprovalEvidenceReader _approvals;
  final ConfirmationAuthorizer _authorizer;
  final Canonicalizer _canonicalizer;
  final TransactionalSqlExecutor? _transactionExecutor;
  static final Expando<Map<String, Completer<void>>> _inMemoryTokenLocks =
      Expando<Map<String, Completer<void>>>('inMemoryTokenLocks');
  Future<ConfirmationToken> prepare({
    required String actionId,
    required String toolName,
    required Object? arguments,
    required Map<String, Object?> preview,
  }) async {
    if (actionId.isEmpty || toolName.isEmpty) {
      throw ConfirmationFailure.contextMismatch();
    }
    final actor = await _actors.currentActor();
    final now = _clock.now();
    final descriptor = await _descriptors.descriptor(toolName);
    if (descriptor == null || descriptor.name != toolName) {
      throw ConfirmationFailure.contextMismatch();
    }
    final context = await _contexts.resolveContext(actor, actionId, toolName);
    if (context.tenantId != actor.tenantId) {
      throw ConfirmationFailure.contextMismatch();
    }
    final policy = await _policies.resolvePolicy(
      actor,
      context,
      actionId,
      toolName,
    );
    if (policy == null ||
        !policy.allowsCommit ||
        !policy.validUntil.isAfter(now)) {
      throw ConfirmationFailure.policyDenied();
    }

    final proposal = Proposal(
      proposalId: 'cnf-${TokenEnvelope.newJti()}',
      proposalVersion: 1,
      actionId: actionId,
      toolName: toolName,
      proposerId: actor.id,
      principal: policy.commitPrincipal,
      argsFingerprint: ArgumentsFingerprint.fromArguments(
        arguments,
        _canonicalizer,
      ),
      descriptorDigest: DescriptorDigest.forDescriptor(
        descriptor,
        _canonicalizer,
      ),
      expiresAt: now.add(Duration(seconds: policy.confirmationTtlSeconds)),
      preview: preview,
    );
    final token = _protocol.prepare(proposal, now, actor.tenantId);
    await _records.save(
      ConfirmationRecord(
        tenantId: actor.tenantId,
        proposal: proposal,
        context: context,
        policy: policy,
        tokenDigest: _digestToken(token.value),
      ),
    );
    return token;
  }

  Future<ConfirmationToken> commit({
    required String token,
    required Object? arguments,
    SqlExecutor? ambientTx,
  }) async {
    final actor = await _actors.currentActor();
    final now = _clock.now();
    final envelope = TokenEnvelope.parse(
      token: token,
      keys: _keys,
      now: now,
      expectedIss: _issuer,
      expectedAud: _audience,
    );
    final parsed = ConfirmationToken.fromEnvelope(envelope);

    Future<
      ({
        ConfirmationRecord record,
        ArgumentsFingerprint actual,
        DescriptorDigest currentDigest,
        DateTime now,
      })
    >
    admitCommit() async {
      final commitNow = _clock.now();
      final record = await _loadRecord(
        parsed.proposalId,
        parsed.proposalVersion,
        ambientTx: ambientTx,
      );
      if (record == null) throw ConfirmationFailure.recordMissing();
      final proposal = record.proposal;
      if (proposal.state != ProposalState.pending) {
        throw ConfirmationFailure.spent();
      }
      if (record.tenantId != actor.tenantId ||
          record.context.tenantId != actor.tenantId ||
          envelope.tenantId != actor.tenantId ||
          record.tokenDigest != _digestToken(token) ||
          parsed.proposalId != proposal.proposalId ||
          parsed.proposalVersion != proposal.proposalVersion ||
          parsed.actionId != proposal.actionId ||
          parsed.toolName != proposal.toolName ||
          parsed.principal != proposal.principal) {
        throw ConfirmationFailure.contextMismatch();
      }
      if (!parsed.expiresAt.isAfter(commitNow) ||
          !proposal.expiresAt.isAfter(commitNow)) {
        throw ConfirmationFailure.expired();
      }

      final actual = ArgumentsFingerprint.fromArguments(
        arguments,
        _canonicalizer,
      );
      if (actual.value != proposal.argsFingerprint.value ||
          parsed.argsFingerprint.value != actual.value) {
        throw ConfirmationFailure.argsMismatch();
      }
      final descriptor = await _descriptors.descriptor(proposal.toolName);
      if (descriptor == null) throw ConfirmationFailure.contextMismatch();
      final currentDigest = DescriptorDigest.forDescriptor(
        descriptor,
        _canonicalizer,
      );
      if (currentDigest.value != proposal.descriptorDigest.value ||
          parsed.descriptorDigest.value != currentDigest.value) {
        throw DescriptorDrift(
          expected: proposal.descriptorDigest,
          actual: currentDigest,
        );
      }

      await _consumeToken(
        tenantId: envelope.tenantId,
        tokenId: envelope.jti,
        tokenDigestHex: _digestTokenHex(token),
        purpose: TokenPurpose.confirmation,
        expiresAt: parsed.expiresAt,
        now: commitNow,
        ambientTx: ambientTx,
      );
      return (
        record: record,
        actual: actual,
        currentDigest: currentDigest,
        now: commitNow,
      );
    }

    final store = _store;
    final admitted =
        ambientTx == null && store is InMemoryConfirmationTokenStore
        ? await _withInMemoryTokenLock(
            store,
            _inMemoryTokenLockKey(
              tenantId: envelope.tenantId,
              tokenId: envelope.jti,
            ),
            admitCommit,
          )
        : await admitCommit();
    final record = admitted.record;
    final proposal = record.proposal;
    final actual = admitted.actual;
    final currentDigest = admitted.currentDigest;
    final commitNow = admitted.now;

    try {
      final policy = await _policies.resolvePolicy(
        actor,
        record.context,
        proposal.actionId,
        proposal.toolName,
      );
      if (policy == null ||
          !policy.allowsCommit ||
          !policy.validUntil.isAfter(commitNow)) {
        throw ConfirmationFailure.policyDenied();
      }
      if (!policy.matches(record.policy)) {
        throw ConfirmationFailure.policyChanged();
      }
      if (actor.id != policy.commitPrincipal) {
        throw ConfirmationFailure.principalMismatch();
      }

      final requirement = policy.approvalRequirement;
      if (requirement.mode != ApprovalMode.none) {
        final evidence = await _approvals.read(record);
        if (evidence == null) throw ConfirmationFailure.approvalMissing();
        if (evidence.status != ApprovalStatus.approved ||
            !evidence.expiresAt.isAfter(commitNow)) {
          throw ConfirmationFailure.approvalStale();
        }
        if (!evidence.matches(record)) {
          throw ConfirmationFailure.approvalMismatch();
        }
        if (evidence.approverIds.length < requirement.quorum) {
          throw ConfirmationFailure.quorumInsufficient();
        }
        if (requirement.separateFromProposer &&
            evidence.approverIds.contains(proposal.proposerId)) {
          throw ConfirmationFailure.separationViolation();
        }
      }

      final request = AuthorizationRequest(
        actor: actor,
        tenantId: record.tenantId,
        resourceId: record.context.resourceId,
        actionId: proposal.actionId,
        toolName: proposal.toolName,
        proposalId: proposal.proposalId,
        proposalVersion: proposal.proposalVersion,
        argsFingerprint: actual,
        descriptorDigest: currentDigest,
        policyId: policy.policyId,
        policyRevision: policy.revision,
        environmentAttributes: record.context.environmentAttributes,
        riskAttributes: record.context.riskAttributes,
        delegationId: record.context.delegationId,
      );
      if (!(await _authorizer.authorize(request)).isAllowed) {
        throw ConfirmationFailure.authorizationDenied();
      }

      await _refineOutcome(
        tenantId: envelope.tenantId,
        tokenId: envelope.jti,
        outcome: TokenConsumeOutcome.authorized,
        ambientTx: ambientTx,
      );
      return parsed;
    } on ConfirmationFailure catch (failure) {
      await _refineOutcomeForFailure(
        envelope.tenantId,
        envelope.jti,
        failure,
        ambientTx: ambientTx,
      );
      rethrow;
    }
  }

  /// Atomically invalidates [token] and issues a successor proposal/token
  /// bound to [editedArguments] and [editedPreview] without re-running an LLM.
  ///
  /// When [ambientTx] is supplied, token invalidation and both record writes
  /// execute inside [ambientTx] via [TransactionalConfirmationRecordStore].
  /// When [ambientTx] is `null`, SQL-backed stores automatically run inside a
  /// single [TransactionalSqlExecutor.transaction] so any persistence failure
  /// rolls back token invalidation and leaves the original draft valid.
  Future<ConfirmationToken> supersedeForEdit({
    required String token,
    required Object? editedArguments,
    required Map<String, Object?> editedPreview,
    SqlExecutor? ambientTx,
  }) async {
    final records = _records;
    final store = _store;
    if (ambientTx != null) {
      if (store is InMemoryConfirmationTokenStore) {
        throw StateError(
          'ConfirmationService.supersedeForEdit with ambientTx cannot use '
          'InMemoryConfirmationTokenStore because in-memory token state does '
          'not roll back with SQL transactions.',
        );
      }
      if (records is! TransactionalConfirmationRecordStore) {
        throw StateError(
          'ConfirmationService.supersedeForEdit with ambientTx requires a '
          'TransactionalConfirmationRecordStore so token invalidation and '
          'proposal updates co-commit atomically.',
        );
      }
      return _supersedeInTx(
        token: token,
        editedArguments: editedArguments,
        editedPreview: editedPreview,
        ambientTx: ambientTx,
        records: records,
      );
    }

    if (store is InMemoryConfirmationTokenStore) {
      if (_transactionExecutor != null ||
          records is TransactionalConfirmationRecordStore) {
        throw StateError(
          'ConfirmationService.supersedeForEdit cannot combine '
          'InMemoryConfirmationTokenStore with SQL transactionExecutor or '
          'TransactionalConfirmationRecordStore because in-memory token state '
          'does not roll back with SQL transactions.',
        );
      }
      if (records is! AtomicConfirmationRecordStore) {
        throw StateError(
          'ConfirmationService.supersedeForEdit with '
          'InMemoryConfirmationTokenStore requires an '
          'AtomicConfirmationRecordStore so token invalidation and both '
          'proposal record writes transition atomically.',
        );
      }
      return _supersedeInMemory(
        token: token,
        editedArguments: editedArguments,
        editedPreview: editedPreview,
        store: store,
        records: records,
      );
    }

    final txRunner =
        _transactionExecutor ??
        (store is SqlConfirmationTokenStore ? store.transactionExecutor : null);
    if (txRunner != null && records is TransactionalConfirmationRecordStore) {
      if (store is SqlConfirmationTokenStore &&
          store.dialect == SqlDialect.sqliteStrict) {
        if (txRunner is! ImmediateTransactionalSqlExecutor) {
          throw StateError(
            'ConfirmationService.supersedeForEdit with SqlDialect.sqliteStrict '
            'and ambientTx == null requires an '
            'ImmediateTransactionalSqlExecutor (BEGIN IMMEDIATE).',
          );
        }
        return txRunner.immediateTransaction(
          (tx) => _supersedeInTx(
            token: token,
            editedArguments: editedArguments,
            editedPreview: editedPreview,
            ambientTx: tx,
            records: records,
          ),
        );
      }
      return txRunner.transaction(
        (tx) => _supersedeInTx(
          token: token,
          editedArguments: editedArguments,
          editedPreview: editedPreview,
          ambientTx: tx,
          records: records,
        ),
      );
    }

    throw StateError(
      'ConfirmationService.supersedeForEdit without ambientTx requires a '
      'TransactionalSqlExecutor and TransactionalConfirmationRecordStore to '
      'guarantee atomic token invalidation and successor persistence.',
    );
  }

  Future<ConfirmationToken> _supersedeInTx({
    required String token,
    required Object? editedArguments,
    required Map<String, Object?> editedPreview,
    required SqlExecutor ambientTx,
    required TransactionalConfirmationRecordStore records,
  }) async {
    final prepared = await _prepareSupersede(
      token: token,
      editedArguments: editedArguments,
      editedPreview: editedPreview,
      loadRecord: (proposalId, proposalVersion) =>
          records.recordInTx(proposalId, proposalVersion, ambientTx),
    );

    await _store.supersede(
      tenantId: prepared.envelope.tenantId,
      tokenId: prepared.envelope.jti,
      tokenDigestHex: _digestTokenHex(token),
      purpose: TokenPurpose.confirmation,
      supersededByTokenId: prepared.successorToken.jti,
      expiresAt: prepared.parsed.expiresAt,
      now: prepared.now,
      ambientTx: ambientTx,
    );

    await records.saveInTx(prepared.supersededOriginal, ambientTx);
    await records.saveInTx(prepared.successorRecord, ambientTx);
    return prepared.successorToken;
  }

  Future<ConfirmationToken> _supersedeInMemory({
    required String token,
    required Object? editedArguments,
    required Map<String, Object?> editedPreview,
    required InMemoryConfirmationTokenStore store,
    required AtomicConfirmationRecordStore records,
  }) async {
    final now = _clock.now();
    final envelope = TokenEnvelope.parse(
      token: token,
      keys: _keys,
      now: now,
      expectedIss: _issuer,
      expectedAud: _audience,
    );
    final lockKey = _inMemoryTokenLockKey(
      tenantId: envelope.tenantId,
      tokenId: envelope.jti,
    );

    // Serialize in-memory supersede/commit attempts per (tenantId, tokenId) so
    // a concurrent caller awaits the outcome of an in-flight edit: if the first
    // saveSupersede fails and rolls back, the waiter proceeds cleanly; if it
    // succeeds, the waiter observes the superseded state and throws spent.
    return _withInMemoryTokenLock(store, lockKey, () async {
      final prepared = await _prepareSupersede(
        token: token,
        editedArguments: editedArguments,
        editedPreview: editedPreview,
        loadRecord: records.record,
      );

      await store.supersede(
        tenantId: prepared.envelope.tenantId,
        tokenId: prepared.envelope.jti,
        tokenDigestHex: _digestTokenHex(token),
        purpose: TokenPurpose.confirmation,
        supersededByTokenId: prepared.successorToken.jti,
        expiresAt: prepared.parsed.expiresAt,
        now: prepared.now,
      );

      try {
        await records.saveSupersede(
          supersededOriginal: prepared.supersededOriginal,
          successor: prepared.successorRecord,
        );
      } catch (_) {
        store.revertSupersede(
          tenantId: prepared.envelope.tenantId,
          tokenId: prepared.envelope.jti,
          supersededByTokenId: prepared.successorToken.jti,
        );
        rethrow;
      }
      return prepared.successorToken;
    });
  }

  static String _inMemoryTokenLockKey({
    required String tenantId,
    required String tokenId,
  }) => '$tenantId\x00$tokenId';

  static Future<T> _withInMemoryTokenLock<T>(
    InMemoryConfirmationTokenStore store,
    String lockKey,
    Future<T> Function() action,
  ) async {
    final locks = _inMemoryTokenLocks[store] ??= <String, Completer<void>>{};
    final previous = locks[lockKey];
    final current = Completer<void>();
    locks[lockKey] = current;

    if (previous != null) {
      await previous.future;
    }

    try {
      return await action();
    } finally {
      if (identical(locks[lockKey], current)) {
        locks.remove(lockKey);
      }
      current.complete();
    }
  }

  Future<_PreparedSupersede> _prepareSupersede({
    required String token,
    required Object? editedArguments,
    required Map<String, Object?> editedPreview,
    required Future<ConfirmationRecord?> Function(
      String proposalId,
      int proposalVersion,
    )
    loadRecord,
  }) async {
    final actor = await _actors.currentActor();
    final now = _clock.now();
    final envelope = TokenEnvelope.parse(
      token: token,
      keys: _keys,
      now: now,
      expectedIss: _issuer,
      expectedAud: _audience,
    );
    final parsed = ConfirmationToken.fromEnvelope(envelope);

    final record = await loadRecord(parsed.proposalId, parsed.proposalVersion);
    if (record == null) throw ConfirmationFailure.recordMissing();
    final proposal = record.proposal;
    if (proposal.state != ProposalState.pending) {
      throw ConfirmationFailure.spent();
    }
    if (record.tenantId != actor.tenantId ||
        record.context.tenantId != actor.tenantId ||
        envelope.tenantId != actor.tenantId ||
        record.tokenDigest != _digestToken(token) ||
        parsed.proposalId != proposal.proposalId ||
        parsed.proposalVersion != proposal.proposalVersion ||
        parsed.actionId != proposal.actionId ||
        parsed.toolName != proposal.toolName ||
        parsed.principal != proposal.principal) {
      throw ConfirmationFailure.contextMismatch();
    }
    if (!parsed.expiresAt.isAfter(now) || !proposal.expiresAt.isAfter(now)) {
      throw ConfirmationFailure.expired();
    }

    final descriptor = await _descriptors.descriptor(proposal.toolName);
    if (descriptor == null) throw ConfirmationFailure.contextMismatch();
    final currentDigest = DescriptorDigest.forDescriptor(
      descriptor,
      _canonicalizer,
    );
    if (currentDigest.value != proposal.descriptorDigest.value ||
        parsed.descriptorDigest.value != currentDigest.value) {
      throw DescriptorDrift(
        expected: proposal.descriptorDigest,
        actual: currentDigest,
      );
    }

    final policy = await _policies.resolvePolicy(
      actor,
      record.context,
      proposal.actionId,
      proposal.toolName,
    );
    if (policy == null ||
        !policy.allowsCommit ||
        !policy.validUntil.isAfter(now)) {
      throw ConfirmationFailure.policyDenied();
    }
    if (!policy.matches(record.policy)) {
      throw ConfirmationFailure.policyChanged();
    }

    final successorProposal = Proposal(
      proposalId: 'cnf-${TokenEnvelope.newJti()}',
      proposalVersion: proposal.proposalVersion + 1,
      actionId: proposal.actionId,
      toolName: proposal.toolName,
      proposerId: actor.id,
      principal: policy.commitPrincipal,
      argsFingerprint: ArgumentsFingerprint.fromArguments(
        editedArguments,
        _canonicalizer,
      ),
      descriptorDigest: currentDigest,
      expiresAt: now.add(Duration(seconds: policy.confirmationTtlSeconds)),
      preview: editedPreview,
    );
    final successorToken = _protocol.prepare(
      successorProposal,
      now,
      actor.tenantId,
    );

    return _PreparedSupersede(
      now: now,
      envelope: envelope,
      parsed: parsed,
      successorToken: successorToken,
      supersededOriginal: ConfirmationRecord(
        tenantId: record.tenantId,
        proposal: proposal.supersede(successorProposal.proposalId),
        context: record.context,
        policy: record.policy,
        tokenDigest: record.tokenDigest,
      ),
      successorRecord: ConfirmationRecord(
        tenantId: actor.tenantId,
        proposal: successorProposal,
        context: record.context,
        policy: policy,
        tokenDigest: _digestToken(successorToken.value),
      ),
    );
  }

  Future<ConfirmationRecord?> _loadRecord(
    String proposalId,
    int proposalVersion, {
    SqlExecutor? ambientTx,
  }) {
    final records = _records;
    if (ambientTx != null && records is TransactionalConfirmationRecordStore) {
      return records.recordInTx(proposalId, proposalVersion, ambientTx);
    }
    return records.record(proposalId, proposalVersion);
  }

  Future<void> _consumeToken({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) async {
    await _store.consume(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      expiresAt: expiresAt,
      now: now,
      ambientTx: ambientTx,
    );
  }

  Future<void> _refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) async {
    await _store.refineOutcome(
      tenantId: tenantId,
      tokenId: tokenId,
      outcome: outcome,
      ambientTx: ambientTx,
    );
  }

  Future<void> _refineOutcomeForFailure(
    String tenantId,
    String jti,
    ConfirmationFailure failure, {
    SqlExecutor? ambientTx,
  }) async {
    // Other failures leave the token presented: it is spent either way.
    final outcome = switch (failure.error.code) {
      ConfirmationErrorCodes.policyDenied ||
      ConfirmationErrorCodes.policyChanged => TokenConsumeOutcome.policyDenied,
      ConfirmationErrorCodes.authorizationDenied =>
        TokenConsumeOutcome.authorizationDenied,
      _ => null,
    };
    if (outcome != null) {
      await _refineOutcome(
        tenantId: tenantId,
        tokenId: jti,
        outcome: outcome,
        ambientTx: ambientTx,
      );
    }
  }

  static String _digestToken(String token) =>
      'sha-256:${_digestTokenHex(token)}';

  static String _digestTokenHex(String token) =>
      sha256.convert(utf8.encode(token)).toString();
}

final class _PreparedSupersede {
  const _PreparedSupersede({
    required this.now,
    required this.envelope,
    required this.parsed,
    required this.successorToken,
    required this.supersededOriginal,
    required this.successorRecord,
  });

  final DateTime now;
  final TokenEnvelope envelope;
  final ConfirmationToken parsed;
  final ConfirmationToken successorToken;
  final ConfirmationRecord supersededOriginal;
  final ConfirmationRecord successorRecord;
}

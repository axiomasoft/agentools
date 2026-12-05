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
import 'proposal.dart';
import 'token_envelope.dart';
import 'token_key_provider.dart';
import 'token_consume_outcome.dart';
import 'token_purpose.dart';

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

    final record = await _records.record(
      parsed.proposalId,
      parsed.proposalVersion,
    );
    if (record == null) throw ConfirmationFailure.recordMissing();
    final proposal = record.proposal;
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
      now: now,
      ambientTx: ambientTx,
    );

    try {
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
      if (actor.id != policy.commitPrincipal) {
        throw ConfirmationFailure.principalMismatch();
      }

      final requirement = policy.approvalRequirement;
      if (requirement.mode != ApprovalMode.none) {
        final evidence = await _approvals.read(record);
        if (evidence == null) throw ConfirmationFailure.approvalMissing();
        if (evidence.status != ApprovalStatus.approved ||
            !evidence.expiresAt.isAfter(now)) {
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
  Future<ConfirmationToken> supersedeForEdit({
    required String token,
    required Object? editedArguments,
    required Map<String, Object?> editedPreview,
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

    final record = await _records.record(
      parsed.proposalId,
      parsed.proposalVersion,
    );
    if (record == null) throw ConfirmationFailure.recordMissing();
    final proposal = record.proposal;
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
      proposalId: proposal.proposalId,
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

    final store = _store;
    if (store is AmbientTxConfirmationTokenStore) {
      await store.supersede(
        tenantId: envelope.tenantId,
        tokenId: envelope.jti,
        tokenDigestHex: _digestTokenHex(token),
        purpose: TokenPurpose.confirmation,
        supersededByTokenId: successorToken.jti,
        expiresAt: parsed.expiresAt,
        now: now,
        ambientTx: ambientTx,
      );
    } else {
      if (ambientTx != null) {
        throw UnsupportedError(
          'ConfirmationTokenStore does not support ambientTx.',
        );
      }
      await store.consume(
        tenantId: envelope.tenantId,
        tokenId: envelope.jti,
        tokenDigestHex: _digestTokenHex(token),
        purpose: TokenPurpose.confirmation,
        expiresAt: parsed.expiresAt,
        now: now,
      );
      await store.refineOutcome(
        tenantId: envelope.tenantId,
        tokenId: envelope.jti,
        outcome: TokenConsumeOutcome.policyDenied,
      );
    }

    await _records.save(
      ConfirmationRecord(
        tenantId: actor.tenantId,
        proposal: successorProposal,
        context: record.context,
        policy: policy,
        tokenDigest: _digestToken(successorToken.value),
      ),
    );
    return successorToken;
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
    final store = _store;
    if (store is AmbientTxConfirmationTokenStore) {
      await store.consume(
        tenantId: tenantId,
        tokenId: tokenId,
        tokenDigestHex: tokenDigestHex,
        purpose: purpose,
        expiresAt: expiresAt,
        now: now,
        ambientTx: ambientTx,
      );
      return;
    }
    if (ambientTx != null) {
      throw UnsupportedError(
        'ConfirmationTokenStore does not support ambientTx.',
      );
    }
    await store.consume(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      expiresAt: expiresAt,
      now: now,
    );
  }

  Future<void> _refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) async {
    final store = _store;
    if (store is AmbientTxConfirmationTokenStore) {
      await store.refineOutcome(
        tenantId: tenantId,
        tokenId: tokenId,
        outcome: outcome,
        ambientTx: ambientTx,
      );
      return;
    }
    if (ambientTx != null) {
      throw UnsupportedError(
        'ConfirmationTokenStore does not support ambientTx.',
      );
    }
    await store.refineOutcome(
      tenantId: tenantId,
      tokenId: tokenId,
      outcome: outcome,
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

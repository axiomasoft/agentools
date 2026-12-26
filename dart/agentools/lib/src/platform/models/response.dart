import 'enums.dart';
import 'primitives.dart';
import 'request.dart';

final class ModelUsage {
  ModelUsage({
    this.inputTokens,
    this.outputTokens,
    this.cacheReadTokens,
    this.cacheWriteTokens,
  }) {
    if ([
      inputTokens,
      outputTokens,
      cacheReadTokens,
      cacheWriteTokens,
    ].any((v) => v != null && (v < 0 || v > 9007199254740991))) {
      throw ArgumentError('Invalid usage fact');
    }
  }
  final int? inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens;

  ModelUsage mergedWith(ModelUsage update) => ModelUsage(
    inputTokens: update.inputTokens ?? inputTokens,
    outputTokens: update.outputTokens ?? outputTokens,
    cacheReadTokens: update.cacheReadTokens ?? cacheReadTokens,
    cacheWriteTokens: update.cacheWriteTokens ?? cacheWriteTokens,
  );

  ModelCertainty get certainty => inputTokens == null || outputTokens == null
      ? ModelCertainty.unknown
      : ModelCertainty.known;
}

final class ModelNormalizedError {
  ModelNormalizedError(
    this.code,
    this.retryClass,
    this.certainty,
    this.traceRef, {
    this.diagnosticRef,
  }) {
    final retries = <String, Set<ModelRetryClass>>{
      'invalid_input': {ModelRetryClass.never},
      'cancelled': {ModelRetryClass.never},
      'integrity_conflict': {ModelRetryClass.never, ModelRetryClass.manual},
      'access_denied': {
        ModelRetryClass.never,
        ModelRetryClass.afterPolicyRefresh,
      },
      'confirmation_invalid': {
        ModelRetryClass.never,
        ModelRetryClass.afterPolicyRefresh,
      },
      'optimistic_conflict': {
        ModelRetryClass.safeSameKey,
        ModelRetryClass.statusLookup,
      },
      'stale_claim': {ModelRetryClass.statusLookup},
      for (final c in [
        'provider_timeout',
        'invocation_unknown',
        'effect_unknown',
        'delivery_unknown',
        'manual_resolution_required',
      ])
        c: {ModelRetryClass.statusLookup, ModelRetryClass.manual},
      'deadline_exceeded': {
        ModelRetryClass.never,
        ModelRetryClass.statusLookup,
        ModelRetryClass.manual,
      },
      'deployment_unavailable': {
        ModelRetryClass.afterPolicyRefresh,
        ModelRetryClass.newInvocation,
      },
      for (final c in [
        'unauthenticated',
        'policy_conflict',
        'stale_context',
        'confirmation_required',
        'capability_unavailable',
        'admission_denied',
      ])
        c: {ModelRetryClass.afterPolicyRefresh},
    };
    if (!(retries[code]?.contains(retryClass) ?? false) ||
        ([
              'invocation_unknown',
              'effect_unknown',
              'delivery_unknown',
              'manual_resolution_required',
            ].contains(code) &&
            certainty != ModelCertainty.unknown) ||
        (certainty == ModelCertainty.unknown &&
            ![
              ModelRetryClass.statusLookup,
              ModelRetryClass.manual,
            ].contains(retryClass))) {
      throw ArgumentError('Invalid normalized error');
    }
    if (diagnosticRef != null) traceRef.sameTenant(diagnosticRef!);
  }
  final String code;
  final ModelRetryClass retryClass;
  final ModelCertainty certainty;
  final ModelRef traceRef;
  final ModelRef? diagnosticRef;

  String get publicMessageKey => 'agentools.platform.$code';
}

final class ModelResponse {
  ModelResponse({
    required this.invocationId,
    required this.requestedDeployment,
    this.actualDeployment,
    this.providerRequestId,
    required this.finishReason,
    List<ModelContentPart> parts = const [],
    List<ModelProposal> proposals = const [],
    this.structured,
    this.refusal,
    ModelUsage? usage,
    this.adapterVersion = 'transport/v1',
    this.error,
    this.partial = false,
    this.continuation,
    this.latencyMs,
  }) : parts = List.unmodifiable(parts),
       proposals = List.unmodifiable(proposals),
       usage = usage ?? ModelUsage() {
    invocationId.sameTenant(requestedDeployment.ref);
    for (final ref in [
      actualDeployment?.ref,
      error?.traceRef,
      continuation?.encryptedRef,
      ...parts.map((v) => v.ref),
    ]) {
      if (ref != null) invocationId.sameTenant(ref);
    }
    final proposalRefs = <String>{};
    for (final proposal in proposals) {
      invocationId.same(proposal.invocationId);
      if (!proposalRefs.add(proposal.providerProposalRef)) {
        throw const ModelContractException('integrity_conflict');
      }
    }
    if (adapterVersion.isEmpty ||
        (error?.certainty == ModelCertainty.unknown &&
            finishReason != ModelFinishReason.unknown) ||
        (finishReason == ModelFinishReason.completed &&
            (partial || proposals.isNotEmpty || error != null)) ||
        (finishReason == ModelFinishReason.toolProposal &&
            (partial || proposals.isEmpty || error != null)) ||
        (finishReason == ModelFinishReason.refusal &&
            (refusal == null || refusal!.isEmpty)) ||
        (refusal != null && finishReason != ModelFinishReason.refusal) ||
        (finishReason == ModelFinishReason.error && error == null) ||
        (latencyMs != null && latencyMs! < 0)) {
      throw ArgumentError('Inconsistent response');
    }
  }

  final ModelRef invocationId;
  final ModelDeployment requestedDeployment;
  final ModelDeployment? actualDeployment;
  final String? providerRequestId, refusal;
  final ModelFinishReason finishReason;
  final List<ModelContentPart> parts;
  final List<ModelProposal> proposals;
  final ModelStructuredResult? structured;
  final ModelUsage usage;
  final String adapterVersion;
  final ModelNormalizedError? error;
  final bool partial;
  final ModelContinuationRef? continuation;
  final int? latencyMs;

  void assertFor(ModelRequest request, ModelDeployment deployment) {
    request.invocationId.same(invocationId);
    deployment.ref.same(requestedDeployment.ref);
    if (deployment.provider != requestedDeployment.provider ||
        deployment.account != requestedDeployment.account ||
        deployment.region != requestedDeployment.region ||
        deployment.model != requestedDeployment.model) {
      throw const ModelContractException('integrity_conflict');
    }
  }
}

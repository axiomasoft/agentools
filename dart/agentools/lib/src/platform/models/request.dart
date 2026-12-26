import 'enums.dart';
import 'primitives.dart';

final class ModelTool {
  ModelTool(this.name, this.description, this.inputSchema) {
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_.-]{0,127}$').hasMatch(name) ||
        inputSchema.value['type'] != 'object') {
      throw ArgumentError('Named object schema required');
    }
  }
  final String name, description;
  final ModelJsonObject inputSchema;
}

final class ModelOutputSchema {
  ModelOutputSchema(this.name, this.schema, {this.strict = true}) {
    if (name.isEmpty) {
      throw ArgumentError('Named schema required');
    }
  }
  final String name;
  final ModelJsonObject schema;
  final bool strict;
}

final class ModelGenerationOptions {
  ModelGenerationOptions({
    this.maxOutputTokens = 1024,
    this.temperature,
    this.topP,
  }) {
    if (maxOutputTokens < 1 ||
        maxOutputTokens > 9007199254740991 ||
        (temperature != null &&
            (!temperature!.isFinite || temperature! < 0 || temperature! > 2)) ||
        (topP != null && (!topP!.isFinite || topP! < 0 || topP! > 1))) {
      throw ArgumentError('Invalid generation limits');
    }
  }
  final int maxOutputTokens;
  final double? temperature, topP;
}

sealed class ModelOption {
  ModelCapability get capability;
}

final class ModelVisionOption extends ModelOption {
  ModelVisionOption(this.detail);
  final VisionDetail detail;
  @override
  ModelCapability get capability => ModelCapability.vision;
}

final class ModelProviderOption extends ModelOption {
  ModelProviderOption(this.provider, this.name, this.value) {
    if (provider.isEmpty || name.isEmpty) {
      throw ArgumentError('Provider option owner/name required');
    }
  }
  final String provider, name;
  final ModelJsonObject value;
  @override
  ModelCapability get capability => ModelCapability.providerOptions;
}

final class ModelCacheIntent {
  ModelCacheIntent({
    this.mode = ModelCacheMode.bypass,
    this.key,
    this.ttlSeconds,
  }) {
    if ((mode == ModelCacheMode.bypass &&
            (key != null || ttlSeconds != null)) ||
        (mode != ModelCacheMode.bypass &&
            (key == null || ttlSeconds == null || ttlSeconds! < 1))) {
      throw ArgumentError('Scoped cache intent and TTL required');
    }
  }
  final ModelCacheMode mode;
  final ModelRef? key;
  final int? ttlSeconds;
}

abstract interface class ModelCancellationSignal {
  bool get isCancellationRequested;
}

final class ModelContinuationRef {
  ModelContinuationRef(
    this.encryptedRef,
    this.provider,
    this.account,
    this.region,
    this.expiresAt,
  ) {
    if ([provider, account, region].any((v) => v.isEmpty) || !expiresAt.isUtc) {
      throw ArgumentError('Continuation binding required');
    }
  }
  final ModelRef encryptedRef;
  final String provider, account, region;
  final DateTime expiresAt;

  void assertUsable(ModelDeployment deployment, DateTime now) {
    encryptedRef.sameTenant(deployment.ref);
    if (provider != deployment.provider ||
        account != deployment.account ||
        region != deployment.region ||
        !now.isBefore(expiresAt)) {
      throw const ModelContractException('access_denied');
    }
  }
}

final class ModelRequest {
  ModelRequest({
    required this.invocationId,
    required List<ModelMessage> messages,
    required this.contextSnapshotRef,
    required this.contextSnapshotHash,
    required this.credentialRef,
    required this.deadline,
    this.cancellation,
    this.system = '',
    this.policy = '',
    List<ModelTool> tools = const [],
    this.outputSchema,
    ModelGenerationOptions? generation,
    List<ModelOption> options = const [],
    ModelCacheIntent? cache,
    this.continuation,
  }) : messages = List.unmodifiable(messages),
       tools = List.unmodifiable(tools),
       options = List.unmodifiable(options),
       generation = generation ?? ModelGenerationOptions(),
       cache = cache ?? ModelCacheIntent() {
    if (messages.isEmpty ||
        !deadline.isUtc ||
        !RegExp(r'^sha-256:[a-f0-9]{64}$').hasMatch(contextSnapshotHash) ||
        tools.map((v) => v.name).toSet().length != tools.length) {
      throw ArgumentError('Invalid model request');
    }
    for (final ref in [
      contextSnapshotRef,
      credentialRef,
      this.cache.key,
      continuation?.encryptedRef,
      ...messages.expand((v) => v.parts.map((v) => v.ref)),
      ...messages.expand((v) => v.proposals.map((v) => v.invocationId)),
    ]) {
      if (ref != null) invocationId.sameTenant(ref);
    }
  }

  final ModelRef invocationId, contextSnapshotRef, credentialRef;
  final String contextSnapshotHash, system, policy;
  final List<ModelMessage> messages;
  final DateTime deadline;
  final ModelCancellationSignal? cancellation;
  final List<ModelTool> tools;
  final ModelOutputSchema? outputSchema;
  final ModelGenerationOptions generation;
  final List<ModelOption> options;
  final ModelCacheIntent cache;
  final ModelContinuationRef? continuation;

  Set<ModelCapability> requiredCapabilities({bool stream = false}) => {
    ModelCapability.text,
    ...messages.expand((v) => v.parts.map((v) => v.capability)),
    ...options.map((v) => v.capability),
    if (tools.isNotEmpty ||
        messages.any((v) => v.role == ModelRole.tool || v.proposals.isNotEmpty))
      ModelCapability.tools,
    if (outputSchema != null) ModelCapability.structuredOutput,
    if (cache.mode != ModelCacheMode.bypass) ModelCapability.cache,
    if (continuation != null) ModelCapability.continuation,
    if (stream) ModelCapability.streaming,
  };
}

void checkModelPreflight(
  ModelRequest request,
  ModelDeployment deployment,
  DateTime now, {
  bool stream = false,
}) {
  request.invocationId.sameTenant(deployment.ref);
  if (request.cancellation?.isCancellationRequested ?? false) {
    throw const ModelContractException('cancelled');
  }
  if (!now.isBefore(request.deadline)) {
    throw const ModelContractException('deadline_exceeded');
  }
  request.continuation?.assertUsable(deployment, now);
  for (final capability in request.requiredCapabilities(stream: stream)) {
    if (!deployment.supports(capability, now)) {
      throw const ModelContractException('capability_unavailable');
    }
  }
  for (final option in request.options) {
    if (option is ModelProviderOption &&
        option.provider != deployment.provider) {
      throw const ModelContractException('capability_unavailable');
    }
  }
}

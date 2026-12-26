import 'dart:convert';

import 'enums.dart';

final class ModelContractException implements Exception {
  const ModelContractException(this.code);
  final String code;
}

final class ModelRef {
  ModelRef(this.tenant, this.id) {
    if (tenant.isEmpty || id.isEmpty) {
      throw ArgumentError('Scoped identity required');
    }
  }
  final String tenant;
  final String id;

  void sameTenant(ModelRef other) {
    if (tenant != other.tenant) {
      throw const ModelContractException('access_denied');
    }
  }

  void same(ModelRef other) {
    sameTenant(other);
    if (id != other.id) {
      throw const ModelContractException('integrity_conflict');
    }
  }
}

sealed class ModelStructuredResult {}

Object? freezeJsonValue(Object? value, int depth) {
  if (depth > 64) throw ArgumentError('JSON nesting limit');
  if (value == null || value is String || value is bool || value is int) {
    return value;
  }
  if (value is double && value.isFinite) return value;
  if (value is List) {
    return List<Object?>.unmodifiable(
      value.map((v) => freezeJsonValue(v, depth + 1)),
    );
  }
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.unmodifiable(
      value.map((k, v) => MapEntry(k, freezeJsonValue(v, depth + 1))),
    );
  }
  throw ArgumentError('JSON data only');
}

final class ModelJsonObject extends ModelStructuredResult {
  ModelJsonObject(Map<String, Object?> value) : value = _object(value);
  final Map<String, Object?> value;

  static Map<String, Object?> _object(Map<String, Object?> value) =>
      Map.unmodifiable(
        value.map((key, entry) => MapEntry(key, freezeJsonValue(entry, 0))),
      );
}

final class ModelStructuredValue extends ModelStructuredResult {
  ModelStructuredValue(Object? value) : value = freezeJsonValue(value, 0);
  final Object? value;
}

final class ModelCapabilityEvidence {
  ModelCapabilityEvidence(
    this.support,
    this.evidence,
    this.checkedAt,
    this.expiresAt,
    this.evidenceRef,
  ) {
    if (!checkedAt.isUtc ||
        !expiresAt.isUtc ||
        !checkedAt.isBefore(expiresAt) ||
        evidenceRef.isEmpty) {
      throw ArgumentError('Evidence lifetime required');
    }
  }
  final CapabilitySupport support;
  final CapabilityEvidenceTier evidence;
  final DateTime checkedAt;
  final DateTime expiresAt;
  final String evidenceRef;

  bool permits(DateTime now) =>
      support == CapabilitySupport.supported &&
      evidence != CapabilityEvidenceTier.unverified &&
      !now.isBefore(checkedAt) &&
      now.isBefore(expiresAt);
}

final class ModelDeployment {
  ModelDeployment(
    this.ref,
    this.provider,
    this.account,
    this.region,
    this.model,
    Map<ModelCapability, ModelCapabilityEvidence> capabilities,
  ) : capabilities = Map.unmodifiable(capabilities) {
    if ([provider, account, region, model].any((v) => v.isEmpty)) {
      throw ArgumentError('Complete deployment identity required');
    }
  }
  final ModelRef ref;
  final String provider, account, region, model;
  final Map<ModelCapability, ModelCapabilityEvidence> capabilities;

  bool supports(ModelCapability capability, DateTime now) =>
      capabilities[capability]?.permits(now) ?? false;
}

final class ModelContentPart {
  const ModelContentPart.text(String value)
    : kind = ModelContentKind.text,
      text = value,
      ref = null,
      mediaType = null;

  ModelContentPart.reference(
    ModelRef value, {
    this.kind = ModelContentKind.ref,
    this.mediaType,
  }) : ref = value,
       text = null {
    if (kind == ModelContentKind.text ||
        (kind != ModelContentKind.ref &&
            (mediaType == null || mediaType!.isEmpty))) {
      throw ArgumentError('Typed media reference required');
    }
  }

  final ModelContentKind kind;
  final String? text, mediaType;
  final ModelRef? ref;

  ModelCapability get capability => switch (kind) {
    ModelContentKind.text => ModelCapability.text,
    ModelContentKind.ref => ModelCapability.references,
    ModelContentKind.image => ModelCapability.vision,
    ModelContentKind.audio => ModelCapability.audio,
  };
}

final class ModelProposal {
  ModelProposal(
    this.invocationId,
    this.providerProposalRef,
    this.tool,
    this.arguments,
  ) {
    if (providerProposalRef.isEmpty || tool.isEmpty) {
      throw ArgumentError('Proposal identity required');
    }
  }
  final ModelRef invocationId;
  final String providerProposalRef, tool;
  final ModelJsonObject arguments;
}

final class ModelMessage {
  ModelMessage(
    this.role,
    List<ModelContentPart> parts, {
    this.proposalRef,
    List<ModelProposal> proposals = const [],
  }) : parts = List.unmodifiable(parts),
       proposals = List.unmodifiable(proposals) {
    if ((parts.isEmpty && proposals.isEmpty) ||
        ((role == ModelRole.tool) != (proposalRef != null)) ||
        proposalRef == '' ||
        (proposals.isNotEmpty && role != ModelRole.assistant)) {
      throw ArgumentError(
        'Message content, assistant proposals and tool result binding required',
      );
    }
  }
  final ModelRole role;
  final List<ModelContentPart> parts;
  final String? proposalRef;
  final List<ModelProposal> proposals;
}

// Keep dart:convert exercised as the explicit JSON validation boundary for hosts.
ModelJsonObject decodeModelObject(String json) {
  final Object? value;
  try {
    value = jsonDecode(json);
  } on FormatException {
    throw ArgumentError('Expected a JSON object');
  }
  if (value is! Map<String, Object?>) {
    throw ArgumentError('Expected a JSON object');
  }
  return ModelJsonObject(value);
}

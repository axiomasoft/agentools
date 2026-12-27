import 'dart:convert';

import 'enums.dart';
import 'primitives.dart';
import 'request.dart';
import 'response.dart';

abstract interface class ModelTransport {
  Future<ModelResponse> generate(
    ModelRequest request,
    ModelDeployment deployment,
  );
  Stream<ModelEvent> stream(ModelRequest request, ModelDeployment deployment);
}

final class ModelEvent {
  ModelEvent(
    this.invocationId,
    this.sequence,
    this.kind, {
    this.delta,
    this.providerProposalRef,
    this.tool,
    this.usage,
    this.response,
  }) {
    final valid = switch (kind) {
      ModelEventKind.started =>
        delta == null &&
            providerProposalRef == null &&
            tool == null &&
            usage == null &&
            response == null,
      ModelEventKind.textDelta =>
        delta != null &&
            providerProposalRef == null &&
            tool == null &&
            usage == null &&
            response == null,
      ModelEventKind.proposalDelta =>
        delta != null &&
            providerProposalRef != null &&
            providerProposalRef != '' &&
            tool != null &&
            tool != '' &&
            usage == null &&
            response == null,
      ModelEventKind.usage =>
        delta == null &&
            providerProposalRef == null &&
            tool == null &&
            usage != null &&
            response == null,
      ModelEventKind.terminal =>
        delta == null &&
            providerProposalRef == null &&
            tool == null &&
            usage == null &&
            response != null,
    };
    if (sequence < 1 || !valid) throw ArgumentError('Invalid event payload');
    if (response != null) invocationId.same(response!.invocationId);
  }
  final ModelRef invocationId;
  final int sequence;
  final ModelEventKind kind;
  final String? delta, providerProposalRef, tool;
  final ModelUsage? usage;
  final ModelResponse? response;
}

final class ModelStreamState {
  ModelStreamState(this.invocationId);
  final ModelRef invocationId;
  int _sequence = 0;
  String _text = '';
  ModelUsage _usage = ModelUsage();
  ModelResponse? _terminal;
  final Map<String, ({String tool, String arguments})> _proposals = {};

  String get text => _text;
  ModelUsage get usage => _usage;
  ModelResponse? get terminal => _terminal;
  Map<String, ({String tool, String arguments})> get proposalDeltas =>
      Map.unmodifiable(_proposals);
  bool get isUnknown =>
      _terminal == null || _terminal!.finishReason == ModelFinishReason.unknown;

  void accept(ModelEvent event) {
    invocationId.same(event.invocationId);
    if (_terminal != null ||
        event.sequence != _sequence + 1 ||
        ((_sequence == 0) != (event.kind == ModelEventKind.started))) {
      throw const ModelContractException('integrity_conflict');
    }
    final response = event.response;
    if (response != null &&
        !response.partial &&
        [
          ModelFinishReason.completed,
          ModelFinishReason.toolProposal,
        ].contains(response.finishReason)) {
      for (final entry in _proposals.entries) {
        final matches = response.proposals.where(
          (v) => v.providerProposalRef == entry.key,
        );
        if (matches.length != 1 || matches.single.tool != entry.value.tool) {
          throw const ModelContractException('integrity_conflict');
        }
        Object? arguments;
        try {
          arguments = jsonDecode(entry.value.arguments);
        } on FormatException {
          throw const ModelContractException('integrity_conflict');
        }
        if (arguments is! Map<String, Object?> ||
            !_sameJson(arguments, matches.single.arguments.value)) {
          throw const ModelContractException('integrity_conflict');
        }
      }
    }
    if (event.kind == ModelEventKind.proposalDelta) {
      final id = event.providerProposalRef!;
      if (_proposals.containsKey(id) && _proposals[id]!.tool != event.tool) {
        throw const ModelContractException('integrity_conflict');
      }
      _proposals[id] = (
        tool: event.tool!,
        arguments: (_proposals[id]?.arguments ?? '') + event.delta!,
      );
    }
    if (event.kind == ModelEventKind.textDelta) _text += event.delta!;
    if (event.usage != null) _usage = _usage.mergedWith(event.usage!);
    if (event.response != null) {
      _terminal = event.response;
      _usage = _usage.mergedWith(event.response!.usage);
    }
    _sequence = event.sequence;
  }
}

bool _sameJson(Object? left, Object? right) {
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.keys.every(
          (key) => right.containsKey(key) && _sameJson(left[key], right[key]),
        );
  }
  if (left is List && right is List) {
    if (left.length != right.length) {
      return false;
    }
    for (var i = 0; i < left.length; i++) {
      if (!_sameJson(left[i], right[i])) {
        return false;
      }
    }
    return true;
  }
  return left.runtimeType == right.runtimeType && left == right;
}

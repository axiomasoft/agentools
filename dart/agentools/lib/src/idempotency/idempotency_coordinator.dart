import '../contracts/external_effect_probe.dart';
import '../contracts/idempotency_store.dart';
import '../contracts/tool_port.dart';
import '../errors/tool_execution_result.dart';
import '../schema/canonicalizer.dart';
import '../tool/tool_execution_exception.dart';
import 'arguments_fingerprint.dart';
import 'deduplication_state.dart';
import 'idempotency_acquisition.dart';
import 'idempotency_failure.dart';
import 'idempotency_key.dart';
import 'idempotency_lease.dart';
import 'idempotency_request.dart';
import 'idempotency_scope.dart';
import 'lease_duration.dart';
import 'stored_result_digest.dart';
import 'stored_tool_result.dart';
import 'tool_idempotency_capability.dart';
import 'tool_idempotency_catalog.dart';

/// Supported fenced invoke path. Store and catalog are required.
final class IdempotencyCoordinator implements ToolPort {
  IdempotencyCoordinator({
    required IdempotencyStore store,
    required ToolIdempotencyCatalog catalog,
    required ToolPort tools,
    required Canonicalizer canonicalizer,
    required this.tenantId,
    required this.actionId,
    this.leaseDuration = LeaseDuration.defaultDuration,
    this.probe,
    DateTime Function()? clock,
  }) : _store = store,
       _catalog = catalog,
       _tools = tools,
       _canonicalizer = canonicalizer,
       _clock = clock {
    if (tenantId.isEmpty || actionId.isEmpty) {
      throw ArgumentError(
        'Coordinator tenant id and action id must not be empty.',
      );
    }
  }

  final IdempotencyStore _store;
  final ToolIdempotencyCatalog _catalog;
  final ToolPort _tools;
  final Canonicalizer _canonicalizer;
  final String tenantId;
  final String actionId;
  final Duration leaseDuration;
  final ExternalEffectProbe? probe;
  final DateTime Function()? _clock;

  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    try {
      return await _invoke(tool, arguments, idempotencyKey);
    } on ToolExecutionException catch (exception) {
      return ToolExecutionResult.failure(exception.error);
    }
  }

  Future<ToolExecutionResult> _invoke(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    final capability = _catalog.capability(tool);
    if (capability == ToolIdempotencyCapability.unknown &&
        _catalog.isHighRisk(tool)) {
      throw IdempotencyFailure.capabilityUnknown(tool);
    }
    final key = IdempotencyKey.required(idempotencyKey);
    final now = _now();
    final request = IdempotencyRequest(
      scope: IdempotencyScope(tenantId: tenantId, toolName: tool, key: key),
      argumentsFingerprint: ArgumentsFingerprint.fromArguments(
        arguments,
        _canonicalizer,
      ),
      actionId: actionId,
    );
    final acquisition = await _store.acquire(request, now, leaseDuration);
    if (acquisition.state == DeduplicationState.duplicateCompleted) {
      return _replay(acquisition);
    }
    if (acquisition.state == DeduplicationState.concurrentInFlight) {
      return ToolExecutionResult.failure(
        acquisition.error ?? IdempotencyFailure.inFlight(key.value).error,
      );
    }
    final lease = acquisition.lease;
    if (lease == null) {
      throw StateError('A new acquisition must carry a lease.');
    }
    if (acquisition.takeover) {
      final decided = await _takeoverDecision(
        capability,
        tool,
        idempotencyKey,
        lease,
        now,
      );
      if (decided != null) {
        return decided;
      }
    }
    // Renew from the current time: a takeover probe may have run since `now`
    // was read, and a lease counted from then could lapse during the call.
    await _store.heartbeat(lease, _now(), leaseDuration);
    final result = (await _invokeTool(
      tool,
      arguments,
      idempotencyKey,
    )).bounded();
    final stored = _stored(result);
    final digest = StoredResultDigest.fromJcs(
      _canonicalizer.canonicalize(stored.error?.toMap() ?? stored.value ?? {}),
    );
    try {
      if (result.isError) {
        await _store.fail(lease, stored, digest, _now());
      } else {
        await _store.complete(lease, stored, digest, _now());
      }
    } on IdempotencyFailure catch (failure) {
      if (failure.error.code == IdempotencyFailure.lostLease().error.code) {
        return ToolExecutionResult.failure(failure.error);
      }
      rethrow;
    }
    return result;
  }

  /// A typed tool-execution error thrown by the tool is the same outcome as a
  /// returned failure (IDE-23): it is recorded under the lease and replayed as
  /// is (IDE-12, IDE-13) instead of leaving the key in flight until the lease
  /// expires. Any other error means the effect is unknown; it propagates and
  /// the lease is left to expire so that the takeover protocol decides by tool
  /// capability.
  Future<ToolExecutionResult> _invokeTool(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    try {
      return await _tools.call(tool, arguments, idempotencyKey);
    } on ToolExecutionException catch (exception) {
      return ToolExecutionResult.failure(exception.error);
    }
  }

  Future<ToolExecutionResult?> _takeoverDecision(
    ToolIdempotencyCapability capability,
    String tool,
    String idempotencyKey,
    IdempotencyLease lease,
    DateTime now,
  ) async {
    if (capability == ToolIdempotencyCapability.nativeKey) {
      return null;
    }
    if (capability == ToolIdempotencyCapability.readBeforeWrite) {
      final probe = this.probe;
      if (probe == null) {
        return await _storeAmbiguous(lease, now);
      }
      final found = await probe.find(tool, idempotencyKey);
      if (found == null) {
        return null;
      }
      final result = _outcome(found);
      final stored = _stored(result);
      final digest = StoredResultDigest.fromJcs(
        _canonicalizer.canonicalize(
          stored.error?.toMap() ?? stored.value ?? {},
        ),
      );
      if (result.isError) {
        await _store.fail(lease, stored, digest, now);
      } else {
        await _store.complete(lease, stored, digest, now);
      }
      return result;
    }
    return await _storeAmbiguous(lease, now);
  }

  Future<ToolExecutionResult> _storeAmbiguous(
    IdempotencyLease lease,
    DateTime now,
  ) async {
    final error = IdempotencyFailure.ambiguousEffect().error;
    final stored = StoredToolResult(error: error);
    final digest = StoredResultDigest.fromJcs(
      _canonicalizer.canonicalize(error.toMap()),
    );
    await _store.fail(lease, stored, digest, now);
    return ToolExecutionResult.failure(error);
  }

  ToolExecutionResult _replay(IdempotencyAcquisition acquisition) {
    final stored = acquisition.storedResult;
    if (stored == null) {
      throw StateError('A completed duplicate must carry a stored result.');
    }
    final digest = StoredResultDigest.fromJcs(
      _canonicalizer.canonicalize(stored.error?.toMap() ?? stored.value ?? {}),
    );
    if (digest.value != acquisition.storedResultDigest?.value) {
      throw StateError(
        'The stored idempotency result does not match its digest.',
      );
    }
    return _outcome(stored);
  }

  ToolExecutionResult _outcome(StoredToolResult stored) {
    return (stored.error != null
            ? ToolExecutionResult.failure(stored.error!)
            : ToolExecutionResult.success(stored.value ?? {}))
        .bounded();
  }

  StoredToolResult _stored(ToolExecutionResult result) {
    if (result.error != null) {
      return StoredToolResult(error: result.error);
    }
    return StoredToolResult(value: result.value ?? {});
  }

  DateTime _now() => _clock?.call() ?? DateTime.now().toUtc();
}

import '../schema/payload_limit.dart';
import '../persistence/event_store_failure.dart';

/// Redacts audit documents before AuditSink export. Tokens and PII never leave.
final class AuditRedaction {
  static final _identifierValue = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
  static final _sideEffectPattern = RegExp(r'^[a-z][a-z0-9]*\.[a-z0-9_]+$');
  static final _currencyPattern = RegExp(r'^[A-Z]{3}$');
  static final _traceIdPattern = RegExp(r'^[0-9a-f]{32}$');
  static final _spanIdPattern = RegExp(r'^[0-9a-f]{16}$');

  static const _documentEnvelopeAllow = {
    'event_id',
    'action_id',
    'seq',
    'expected_prev_seq',
    'ts',
    'actor',
    'kind',
    'event_version',
    'spec_rev',
    'payload',
    'epoch',
    'prev_hash',
    'tenant_id',
    'global_position',
  };

  static const _allow = {
    'tool_name',
    'side_effect',
    'verdict',
    'limit_name',
    'limit_value',
    'observed',
    'scenario_id',
    'outcome',
    'step_id',
    'tokens_in',
    'tokens_out',
    'amount_minor',
    'currency',
    'price_table_version',
    'trace',
  };

  static const _deny = {
    'arguments',
    'args',
    'prompt',
    'prompts',
    'token',
    'email',
    'pii',
    'password',
    'secret',
    'api_key',
    'authorization',
    'cookie',
    'jwt',
    'bearer',
    'credential',
    'private_key',
    'refresh_token',
    'access_token',
    'session_token',
    'ssn',
    'phone',
    'card_number',
    'cvv',
  };

  static const _sensitiveIdentifierPrefixes = [
    'secret_',
    'password_',
    'api_key_',
    'credential_',
    'private_key_',
    'access_token_',
    'refresh_token_',
    'session_token_',
    'auth_token_',
    'bearer_',
    'cookie_',
    'jwt_',
    'email_',
    'phone_',
    'ssn_',
    'card_',
    'cvv_',
    'pan_',
    'prompt_',
  ];

  void assertPayload(Map<String, dynamic> payload, [String? kind]) {
    for (final entry in payload.entries) {
      final name = entry.key;
      final lower = name.toLowerCase();
      PayloadLimit.auditText.assertFits(name);
      final identifier =
          (name.endsWith('_id') || name.endsWith('_digest')) &&
          !_sensitiveIdentifierPrefixes.any(lower.startsWith);
      final allowed = _allow.contains(name) || identifier;
      if (!allowed || _deny.contains(lower)) {
        throw EventStoreFailure.auditForbiddenField(name);
      }
      final value = entry.value;
      if (value is String) PayloadLimit.auditText.assertFits(value);
      if (identifier &&
          (value is! String || !_identifierValue.hasMatch(value))) {
        throw EventStoreFailure.auditForbiddenField(name);
      }
      if (name == 'trace') {
        if (value is! Map ||
            !value.containsKey('trace_id') ||
            value.keys.any((k) => k != 'trace_id' && k != 'span_id')) {
          throw EventStoreFailure.auditForbiddenField(name);
        }
        for (final field in value.entries) {
          final isTraceId = field.key == 'trace_id';
          final pattern = isTraceId ? _traceIdPattern : _spanIdPattern;
          final allZero = isTraceId ? '0' * 32 : '0' * 16;
          if (field.value is! String ||
              !pattern.hasMatch(field.value as String) ||
              field.value == allZero) {
            throw EventStoreFailure.auditForbiddenField('trace.${field.key}');
          }
        }
        continue;
      }
      final numeric = const {
        'tokens_in',
        'tokens_out',
        'amount_minor',
        'limit_value',
        'observed',
      }.contains(name);
      if (numeric
          ? (value is! int ||
                value.abs() > 9007199254740991 ||
                (name != 'amount_minor' && value < 0))
          : (value is! String || value.isEmpty)) {
        throw EventStoreFailure.auditForbiddenField(name);
      }
    }
    final required = switch (kind) {
      'audit.policy_evaluated' => ['tool_name', 'side_effect', 'verdict'],
      'audit.cost_recorded' => [
        'tokens_in',
        'tokens_out',
        'amount_minor',
        'currency',
        'price_table_version',
      ],
      'audit.limit_exceeded' => ['limit_name', 'limit_value', 'observed'],
      'audit.scenario_run_finished' => ['scenario_id', 'outcome'],
      'audit.compensation_executed' => ['scenario_id', 'step_id'],
      null => <String>[],
      _ => throw EventStoreFailure.auditForbiddenField('kind'),
    };
    for (final field in required) {
      if (!payload.containsKey(field)) {
        throw EventStoreFailure.auditForbiddenField(field);
      }
    }
    const enums = {
      'side_effect': ['read', 'draft', 'write', 'irreversible'],
      'verdict': ['allow', 'ask', 'deny'],
      'outcome': ['COMPLETED', 'FAILED', 'COMPENSATED', 'COMPENSATION_FAILED'],
    };
    for (final entry in enums.entries) {
      if (payload.containsKey(entry.key) &&
          !entry.value.contains(payload[entry.key]) &&
          !(entry.key == 'side_effect' &&
              _sideEffectPattern.hasMatch(payload[entry.key] as String))) {
        throw EventStoreFailure.auditForbiddenField(entry.key);
      }
    }
    if (payload.containsKey('currency') &&
        ((payload['currency'] as String).length != 3 ||
            !_currencyPattern.hasMatch(payload['currency'] as String))) {
      throw EventStoreFailure.auditForbiddenField('currency');
    }
    if (kind == 'audit.limit_exceeded' &&
        (payload['observed'] as int) <= (payload['limit_value'] as int)) {
      throw EventStoreFailure.auditForbiddenField('observed');
    }
    if (payload['outcome'] == 'COMPENSATION_FAILED' &&
        !payload.containsKey('stopped_at_step_id')) {
      throw EventStoreFailure.auditForbiddenField('stopped_at_step_id');
    }
  }

  Map<String, dynamic> redactDocument(Map<String, dynamic> document) {
    for (final key in document.keys) {
      if (!_documentEnvelopeAllow.contains(key)) {
        throw EventStoreFailure.auditForbiddenField(key);
      }
    }
    final rawKind = document['kind'];
    if (rawKind != null && rawKind is! String) {
      throw EventStoreFailure.auditForbiddenField('kind');
    }
    final payload = document['payload'];
    final source = payload is Map
        ? Map<String, dynamic>.from(payload)
        : <String, dynamic>{};
    final clean = <String, dynamic>{};
    for (final entry in source.entries) {
      if (!_deny.contains(entry.key.toLowerCase())) {
        clean[entry.key] = entry.value;
      }
    }
    assertPayload(clean, rawKind as String?);
    return {...document, 'payload': clean};
  }
}

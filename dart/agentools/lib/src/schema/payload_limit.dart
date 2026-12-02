import 'dart:convert';

import '../errors/tool_execution_error.dart';
import '../errors/tool_execution_exception.dart';

/// Inclusive UTF-8 byte limits for protocol payloads.
enum PayloadLimit {
  arguments('tool.max_arguments_bytes', 262144),
  result('tool.max_result_bytes', 1048576),
  event('event_store.max_event_bytes', 2097152),
  auditText('audit.max_field_bytes', 1024);

  const PayloadLimit(this.wireName, this.maximum);
  static const errorCode = 'agentools.budget.limit_exceeded';
  final String wireName;
  final int maximum;

  void assertFits(String text) {
    final observed = utf8.encode(text).length;
    if (observed > maximum) {
      throw ToolExecutionException(
        ToolExecutionError(
          code: errorCode,
          category: 'budget',
          retryable: false,
          title: 'The payload exceeds its byte limit.',
          context: {
            'limit_name': wireName,
            'limit_value': maximum,
            'observed': observed,
          },
        ),
      );
    }
  }
}

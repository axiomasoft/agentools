import '../errors/tool_execution_error.dart';

/// Raised when a value cannot be canonicalized as JCS JSON.
final class CanonicalizationException implements Exception {
  CanonicalizationException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  ToolExecutionError get error => ToolExecutionError(
    code: 'agentools.validation.canonicalization_failed',
    category: 'validation',
    retryable: false,
    title: 'Canonicalization failed.',
    detail: message,
  );

  @override
  String toString() => cause == null ? message : '$message ($cause)';
}

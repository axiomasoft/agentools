import '../ops/remote_task_status.dart';

/// Outcome of `server/discover` plus the complete ordered tool list.
final class McpDiscoverSnapshot {
  const McpDiscoverSnapshot({
    required this.protocolVersion,
    required this.tools,
    this.nextCursor,
  });

  final String protocolVersion;
  final List<McpToolDescriptor> tools;
  final String? nextCursor;
}

/// Minimal tool metadata needed by the core runtime.
final class McpToolDescriptor {
  const McpToolDescriptor({
    required this.name,
    this.description,
    this.inputSchema,
  });

  final String name;
  final String? description;
  final Map<String, dynamic>? inputSchema;
}

/// Initial or follow-up tool invocation.
final class McpToolInvocation {
  const McpToolInvocation({
    required this.toolName,
    required this.arguments,
    this.inputResponses,
    this.requestState,
  });

  final String toolName;
  final Map<String, dynamic> arguments;
  final Map<String, dynamic>? inputResponses;
  final String? requestState;
}

/// MRTR continuation after an `input_required` round (CLR-6..CLR-15).
final class McpClarificationRetry {
  const McpClarificationRetry({
    required this.invocation,
    required this.requestState,
    required this.inputResponses,
  });

  final McpToolInvocation invocation;
  final String requestState;
  final Map<String, dynamic> inputResponses;
}

/// Wire-level tool result mapped into core-owned shapes. Each `resultType`
/// is its own subtype, so a `switch` over a result is exhaustive and no
/// field is present for an outcome it does not belong to.
sealed class McpToolCallResult {
  const McpToolCallResult();
}

/// `resultType: complete`, including a tool-reported error (`isError`).
final class McpToolCompleted extends McpToolCallResult {
  const McpToolCompleted({
    required this.isError,
    required this.content,
    this.structuredContent,
  });

  final bool isError;
  final List<Map<String, dynamic>> content;
  final Map<String, dynamic>? structuredContent;
}

/// `resultType: input_required`; answer with [McpClarificationRetry].
final class McpToolInputRequired extends McpToolCallResult {
  const McpToolInputRequired({required this.inputRequests, this.requestState});

  final Map<String, dynamic> inputRequests;
  final String? requestState;
}

/// `resultType: task`; poll the task with `McpTransport.fetchTaskState`.
final class McpToolTaskCreated extends McpToolCallResult {
  const McpToolTaskCreated({required this.taskId, required this.taskStatus});

  final String taskId;
  final RemoteTaskStatus taskStatus;
}

/// Task state snapshot for long operations (LOP-1, document 07).
final class McpTaskSnapshot {
  const McpTaskSnapshot({
    required this.taskId,
    required this.status,
    this.statusMessage,
  });

  final String taskId;
  final RemoteTaskStatus status;
  final String? statusMessage;
}

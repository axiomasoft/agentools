import 'package:agentools/agentools.dart';
import 'package:mcp_dart/mcp_dart.dart';

McpToolDescriptor mapToolDescriptor(Tool tool) {
  return McpToolDescriptor(
    name: tool.name,
    description: tool.description,
    inputSchema: tool.inputSchema.toJson(),
  );
}

List<Map<String, dynamic>> mapContent(List<Content> content) {
  return content.map((item) => item.toJson()).toList(growable: false);
}

InputResponses? mapInputResponses(Map<String, dynamic>? responses) {
  if (responses == null) {
    return null;
  }
  return InputResponse.mapFromJson(
    responses,
    'McpToolInvocation.inputResponses',
  );
}

Map<String, dynamic> mapInputRequests(InputRequests requests) {
  return InputRequest.mapToJson(requests);
}

McpToolCompleted payloadFailure(ToolExecutionException failure) {
  final error = failure.error.toMap();
  return McpToolCompleted(
    isError: true,
    content: [
      {'type': 'text', 'text': failure.error.title},
    ],
    structuredContent: error,
  );
}

McpToolCallResult mapToolCallResult(BaseResultData result) {
  if (result is InputRequiredResult) {
    final requests = result.inputRequests;
    final requestState = result.requestState;
    if (requests == null) {
      throw FormatException('input_required result must include inputRequests');
    }
    return McpToolInputRequired(
      inputRequests: mapInputRequests(requests),
      requestState: requestState,
    );
  }

  if (result is CreateTaskExtensionResult) {
    return McpToolTaskCreated(
      taskId: result.task.taskId,
      taskStatus: mapTaskStatus(result.task.status),
    );
  }

  if (result is CallToolResult) {
    final content = mapContent(result.content);
    try {
      PayloadLimit.result.assertFits(
        Canonicalizer().canonicalize({
          'content': content,
          if (result.structuredContent != null)
            'structuredContent': result.structuredContent,
        }),
      );
    } on ToolExecutionException catch (failure) {
      return payloadFailure(failure);
    }
    return McpToolCompleted(
      isError: result.isError,
      content: content,
      structuredContent: result.structuredContent,
    );
  }

  throw FormatException('Unexpected tools/call result: ${result.runtimeType}');
}

McpTaskSnapshot mapTask(Task task) {
  return McpTaskSnapshot(
    taskId: task.taskId,
    status: mapTaskStatus(task.status),
    statusMessage: task.statusMessage,
  );
}

RemoteTaskStatus mapTaskStatus(TaskStatus status) {
  return switch (status) {
    TaskStatus.working => RemoteTaskStatus.working,
    TaskStatus.inputRequired => RemoteTaskStatus.inputRequired,
    TaskStatus.completed => RemoteTaskStatus.completed,
    TaskStatus.failed => RemoteTaskStatus.failed,
    TaskStatus.cancelled => RemoteTaskStatus.cancelled,
  };
}

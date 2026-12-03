import '../tool/tool_descriptor.dart';

abstract interface class ToolDescriptorRegistry {
  Future<ToolDescriptor?> descriptor(String toolName);
}

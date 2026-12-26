import 'protocol.dart';

/// Optional host policy hook for vendor-specific descriptor metadata checks.
typedef DescriptorPolicyHook = void Function(
  Map<String, Object?> descriptor,
  String sideEffect,
);

/// Recursive token-boundary validator for boundary-free tool schemas, runtime
/// `tools/call` arguments, `annotations <-> _meta` consistency, and
/// `x-provenance` tags.
abstract final class ForbiddenContextArgumentGuard {
  static const maxDepth = 64;

  static final RegExp _camelBoundary = RegExp(r'([a-z0-9])([A-Z])');
  static final RegExp _tokenSeparator = RegExp(r'[^a-z0-9]+');

  static const _forbiddenSingleTokens = <String>{
    'org',
    'tenant',
    'actor',
    'subject',
    'persona',
    'rls',
    'trusted',
    'principal',
    'caller',
    'session',
  };

  static const _forbiddenTokenPairs = <String>{
    'company_id',
    'account_id',
    'role_id',
    'active_role',
    'on_behalf',
    'placement_epoch',
    'policy_epoch',
    'engagement_epoch',
    'tenant_account',
  };

  static const allowedProvenance = <String>{
    'server_resolved',
    'optimistic_assertion',
    'enum_closed',
    'llm_free',
  };

  /// Splits `camelCase`, `PascalCase`, `kebab-case`, `snake_case`, and dotted
  /// names into lowercase tokens and checks forbidden context boundaries.
  static bool isForbiddenName(String name) {
    final spaced = name.replaceAllMapped(
      _camelBoundary,
      (m) => '${m.group(1)}_${m.group(2)}',
    );
    final tokens = spaced
        .toLowerCase()
        .split(_tokenSeparator)
        .where((token) => token.isNotEmpty)
        .toList();
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (_forbiddenSingleTokens.contains(token) ||
          token.startsWith('impersonat')) {
        return true;
      }
      if (i + 1 < tokens.length &&
          _forbiddenTokenPairs.contains('${token}_${tokens[i + 1]}')) {
        return true;
      }
    }
    return false;
  }

  /// Recursively checks `params.arguments` (or any extra object subtree) for
  /// forbidden context keys up to [maxDepth].
  static void validateArguments(
    Object? arguments, {
    String path = 'arguments',
    int depth = 0,
  }) {
    if (depth > maxDepth) {
      throw StatelessMcpValidationException(
        errorCode: 'boundary_depth_exceeded',
        message: 'Arguments exceed maximum validation depth ($maxDepth).',
        path: path,
      );
    }
    if (arguments is Map) {
      for (final entry in arguments.entries) {
        final key = entry.key.toString();
        final childPath = path.isEmpty ? key : '$path.$key';
        if (isForbiddenName(key)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary argument: $key',
            path: childPath,
          );
        }
        validateArguments(entry.value, path: childPath, depth: depth + 1);
      }
      return;
    }
    if (arguments is List) {
      for (var index = 0; index < arguments.length; index++) {
        validateArguments(
          arguments[index],
          path: '$path[$index]',
          depth: depth + 1,
        );
      }
    }
  }

  /// Validates non-standard extra keys on JSON-RPC `params` for `tools/call`.
  static void validateCallParams(Map<String, Object?> params) {
    const standardParams = <String>{
      'name',
      'arguments',
      'requestState',
      'inputResponses',
      '_meta',
    };
    for (final entry in params.entries) {
      if (entry.key == 'arguments') {
        validateArguments(entry.value, path: 'arguments');
      } else if (!standardParams.contains(entry.key)) {
        if (isForbiddenName(entry.key)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary param: ${entry.key}',
            path: 'params.${entry.key}',
          );
        }
        validateArguments(entry.value, path: 'params.${entry.key}');
      }
    }
  }

  /// Recursively validates `inputSchema` up to [maxDepth].
  static void validateInputSchema(
    Map<String, Object?> inputSchema, {
    String path = 'inputSchema',
    int depth = 0,
  }) {
    if (depth > maxDepth) {
      throw StatelessMcpValidationException(
        errorCode: 'boundary_depth_exceeded',
        message: 'inputSchema exceeds maximum validation depth ($maxDepth).',
        path: path,
      );
    }

    final requiredList = inputSchema['required'];
    if (requiredList is List) {
      for (final item in requiredList) {
        if (item is String && isForbiddenName(item)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary argument in required: $item',
            path: '$path.required.$item',
          );
        }
      }
    }

    if (inputSchema.containsKey('x-provenance')) {
      final provenance = inputSchema['x-provenance'];
      if (provenance is! String || !allowedProvenance.contains(provenance)) {
        throw StatelessMcpValidationException(
          errorCode: 'invalid_provenance',
          message: 'Unsupported x-provenance value: $provenance',
          path: '$path.x-provenance',
        );
      }
    }

    final dependentRequired = inputSchema['dependentRequired'];
    if (dependentRequired is Map) {
      for (final entry in dependentRequired.entries) {
        final key = entry.key.toString();
        final entryPath = '$path.dependentRequired.$key';
        if (isForbiddenName(key)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message:
                'Forbidden context boundary property in dependentRequired: $key',
            path: entryPath,
          );
        }
        final deps = entry.value;
        if (deps is List) {
          for (final dep in deps) {
            if (dep is String && isForbiddenName(dep)) {
              throw StatelessMcpValidationException(
                errorCode: 'boundary_arg_forbidden',
                message:
                    'Forbidden context boundary property in dependentRequired: $dep',
                path: '$entryPath.$dep',
              );
            }
          }
        }
      }
    }

    for (final namedMapKey in const ['properties', 'dependentSchemas']) {
      final map = inputSchema[namedMapKey];
      if (map is Map) {
        for (final entry in map.entries) {
          final name = entry.key.toString();
          final propPath = '$path.$namedMapKey.$name';
          if (isForbiddenName(name)) {
            throw StatelessMcpValidationException(
              errorCode: 'boundary_arg_forbidden',
              message: 'Forbidden context boundary property in schema: $name',
              path: propPath,
            );
          }
          if (entry.value is Map) {
            validateInputSchema(
              Map<String, Object?>.from(entry.value as Map),
              path: propPath,
              depth: depth + 1,
            );
          }
        }
      }
    }

    final dependencies = inputSchema['dependencies'];
    if (dependencies is Map) {
      for (final entry in dependencies.entries) {
        final name = entry.key.toString();
        final depPath = '$path.dependencies.$name';
        if (isForbiddenName(name)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message:
                'Forbidden context boundary property in dependencies: $name',
            path: depPath,
          );
        }
        final value = entry.value;
        if (value is Map) {
          validateInputSchema(
            Map<String, Object?>.from(value),
            path: depPath,
            depth: depth + 1,
          );
        } else if (value is List) {
          for (final item in value) {
            if (item is String && isForbiddenName(item)) {
              throw StatelessMcpValidationException(
                errorCode: 'boundary_arg_forbidden',
                message:
                    'Forbidden context boundary property in dependencies: $item',
                path: '$depPath.$item',
              );
            }
          }
        }
      }
    }

    final propertyNames = inputSchema['propertyNames'];
    if (propertyNames is Map) {
      final pnMap = Map<String, Object?>.from(propertyNames);
      final constName = pnMap['const'];
      if (constName is String && isForbiddenName(constName)) {
        throw StatelessMcpValidationException(
          errorCode: 'boundary_arg_forbidden',
          message:
              'Forbidden context boundary property in propertyNames.const: $constName',
          path: '$path.propertyNames.const',
        );
      }
      final enumNames = pnMap['enum'];
      if (enumNames is List) {
        for (final item in enumNames) {
          if (item is String && isForbiddenName(item)) {
            throw StatelessMcpValidationException(
              errorCode: 'boundary_arg_forbidden',
              message:
                  'Forbidden context boundary property in propertyNames.enum: $item',
              path: '$path.propertyNames.enum.$item',
            );
          }
        }
      }
      validateInputSchema(pnMap, path: '$path.propertyNames', depth: depth + 1);
    }

    for (final subschemaKey in const [
      'additionalProperties',
      'unevaluatedProperties',
      'additionalItems',
      'unevaluatedItems',
      'contains',
      'not',
      'if',
      'then',
      'else',
    ]) {
      final sub = inputSchema[subschemaKey];
      if (sub is Map) {
        validateInputSchema(
          Map<String, Object?>.from(sub),
          path: '$path.$subschemaKey',
          depth: depth + 1,
        );
      }
    }

    final items = inputSchema['items'];
    if (items is Map) {
      validateInputSchema(
        Map<String, Object?>.from(items),
        path: '$path.items',
        depth: depth + 1,
      );
    } else if (items is List) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item is Map) {
          validateInputSchema(
            Map<String, Object?>.from(item),
            path: '$path.items[$i]',
            depth: depth + 1,
          );
        }
      }
    }

    for (final listKeyword in const [
      'prefixItems',
      'allOf',
      'anyOf',
      'oneOf',
    ]) {
      final list = inputSchema[listKeyword];
      if (list is List) {
        for (var i = 0; i < list.length; i++) {
          final branch = list[i];
          if (branch is Map) {
            validateInputSchema(
              Map<String, Object?>.from(branch),
              path: '$path.$listKeyword[$i]',
              depth: depth + 1,
            );
          }
        }
      }
    }

    for (final mapKey in const ['patternProperties', r'$defs', 'definitions']) {
      final defs = inputSchema[mapKey];
      if (defs is Map) {
        for (final entry in defs.entries) {
          final patternKey = entry.key.toString();
          if (mapKey == 'patternProperties' && isForbiddenName(patternKey)) {
            throw StatelessMcpValidationException(
              errorCode: 'boundary_arg_forbidden',
              message:
                  'Forbidden context boundary pattern in patternProperties: $patternKey',
              path: '$path.patternProperties.$patternKey',
            );
          }
          if (entry.value is Map) {
            validateInputSchema(
              Map<String, Object?>.from(entry.value as Map),
              path: '$path.$mapKey.$patternKey',
              depth: depth + 1,
            );
          }
        }
      }
    }
  }

  /// Default vendor metadata policy hook (preserves `com.axioma/security`
  /// `tier3Eligible == false` requirement on irreversible tools).
  static void defaultDescriptorPolicyHook(
    Map<String, Object?> descriptor,
    String sideEffect,
  ) {
    final meta = descriptor['_meta'];
    final securityRaw = meta is Map ? meta['com.axioma/security'] : null;
    if (sideEffect == 'irreversible' && securityRaw is Map) {
      if (securityRaw['tier3Eligible'] == true) {
        throw const StatelessMcpValidationException(
          errorCode: 'annotations_meta_mismatch',
          message: 'irreversible sideEffect requires tier3Eligible == false.',
          path: '_meta.com.axioma/security.tier3Eligible',
        );
      }
    }
  }

  /// Validates a tool descriptor's `inputSchema`, `x-provenance` tags, and
  /// `annotations <-> _meta` `allOf` consistency rules.
  static void validateDescriptor(
    Map<String, Object?> descriptor, {
    DescriptorPolicyHook? policyHook = defaultDescriptorPolicyHook,
  }) {
    final inputSchema = descriptor['inputSchema'];
    if (inputSchema is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor inputSchema must be an object.',
        path: 'inputSchema',
      );
    }
    validateInputSchema(Map<String, Object?>.from(inputSchema));

    final annotationsRaw = descriptor['annotations'];
    final metaRaw = descriptor['_meta'];
    if (annotationsRaw is! Map || metaRaw is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor must include annotations and _meta objects.',
      );
    }
    final annotations = Map<String, Object?>.from(annotationsRaw);
    final meta = Map<String, Object?>.from(metaRaw);
    final actionRaw = meta['dev.agentools/action'];
    if (actionRaw is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor _meta must include dev.agentools/action.',
        path: '_meta.dev.agentools/action',
      );
    }
    final action = Map<String, Object?>.from(actionRaw);

    final sideEffect = action['sideEffect'] ?? action['side_effect'];
    if (sideEffect is! String ||
        !const {
          'read',
          'draft',
          'write',
          'irreversible',
        }.contains(sideEffect)) {
      throw StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Unsupported action sideEffect: $sideEffect',
        path: '_meta.dev.agentools/action.sideEffect',
      );
    }

    final readOnlyHint = annotations['readOnlyHint'];
    final destructiveHint = annotations['destructiveHint'];
    final idempotentHint = annotations['idempotentHint'];
    if (readOnlyHint is! bool ||
        destructiveHint is! bool ||
        idempotentHint is! bool) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'annotations must define boolean readOnlyHint, destructiveHint, and idempotentHint.',
        path: 'annotations',
      );
    }

    if (sideEffect == 'read') {
      if (!readOnlyHint || destructiveHint) {
        throw const StatelessMcpValidationException(
          errorCode: 'annotations_meta_mismatch',
          message: 'read sideEffect requires readOnlyHint == true and destructiveHint == false.',
          path: 'annotations',
        );
      }
    } else if (readOnlyHint) {
      throw StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message:
            'Non-read sideEffect ($sideEffect) requires readOnlyHint == false.',
        path: 'annotations.readOnlyHint',
      );
    }

    if (sideEffect == 'irreversible' && !destructiveHint) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'irreversible sideEffect requires destructiveHint == true.',
        path: 'annotations.destructiveHint',
      );
    }

    final idempotentCommit =
        action['idempotentCommit'] ?? action['idempotent_commit'];
    if (idempotentCommit == true && !idempotentHint) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'idempotentCommit == true requires idempotentHint == true.',
        path: 'annotations.idempotentHint',
      );
    }

    final confirmation = action['confirmation'];
    if ((sideEffect == 'write' || sideEffect == 'irreversible') &&
        confirmation != null &&
        confirmation != 'confirm') {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'write/irreversible actions require confirmation == confirm.',
        path: '_meta.dev.agentools/action.confirmation',
      );
    }

    policyHook?.call(descriptor, sideEffect);
  }
}

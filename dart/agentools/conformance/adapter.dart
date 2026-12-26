import 'dart:convert';
import 'dart:io';

import 'package:agentools/agentools.dart';

import 'sdk_conformance_engine.dart';

Future<void> main(List<String> args) async {
  final engine = SdkConformanceEngine();
  String? protocol;
  String? revision;
  final goldenPairs = <String, Map<String, dynamic>>{};
  final declaredLevel = _readDeclaredLevel();
  var fixedClock = '2000-01-01T00:00:00Z';
  var fixedSeed = 'agentools-conformance';

  while (true) {
    final line = stdin.readLineSync();
    if (line == null) {
      break;
    }
    if (line.isEmpty) {
      continue;
    }
    try {
      final message = jsonDecode(line);
      if (message is! Map) {
        throw StateError('harness message must be an object');
      }
      final type = message['type'];
      switch (type) {
        case 'start':
          protocol = message['harness_protocol_version']?.toString();
          revision = message['spec_rev']?.toString();
          if (protocol != '1.1' || (revision != 'v1')) {
            throw StateError('unsupported harness protocol or revision');
          }
          engine.bindSpecRevision(revision!);
          _emit({
            'type': 'ready',
            'sdk': 'agentools/sdk',
            'spec_rev': revision,
            'declared_level': declaredLevel,
          });
        case 'config':
          if (message['fixed_clock'] is String) {
            fixedClock = message['fixed_clock'] as String;
          }
          if (message['fixed_seed'] is String) {
            fixedSeed = message['fixed_seed'] as String;
          }
          engine.configure(fixedClock, fixedSeed);
        case 'golden_pair':
          // Validate raw JSON before jsonDecode collapses duplicate object keys.
          Canonicalizer().canonicalizeJson(line);
          final vectorId = message['vector_id']?.toString();
          if (vectorId != null) {
            goldenPairs[vectorId] = Map<String, dynamic>.from(message);
          }
        case 'run':
          if (protocol == null ||
              revision == null ||
              message['vector_id'] is! String ||
              message['vector'] is! Map) {
            throw StateError('run before start or malformed run');
          }
          final vectorId = message['vector_id'] as String;
          final vector = Map<String, dynamic>.from(message['vector'] as Map);
          if (goldenPairs.containsKey(vectorId)) {
            final pair = goldenPairs[vectorId]!;
            final golden = pair['golden']?.toString() ?? '';
            final canonicalizer = Canonicalizer();
            late final String canonical;
            if (golden.startsWith('sha-256:')) {
              canonical = ArgumentsFingerprint.fromArguments(
                pair['input'],
                canonicalizer,
              ).value;
            } else {
              canonical = canonicalizer.canonicalize(pair['input']);
            }
            final eol = golden.endsWith('\r\n')
                ? '\r\n'
                : golden.endsWith('\n')
                ? '\n'
                : '';
            final output = canonical + eol;
            final outcome = output == golden ? 'completed' : 'failed';
            _emit({
              'type': 'result',
              'vector_id': vectorId,
              'outcome': outcome,
              'final_state': outcome,
              'canonical': output,
              'canonical_golden': golden,
            });
            break;
          }

          final fresh = SdkConformanceEngine();
          fresh.bindSpecRevision(revision);
          fresh.configure(fixedClock, fixedSeed);
          await fresh.run(vectorId, vector, (probe) {
            _emit(probe);
            final reply = stdin.readLineSync();
            if (reply == null) {
              throw StateError('runner closed probe channel');
            }
            final decoded = jsonDecode(reply);
            if (decoded is! Map || decoded['type'] != 'probe_result') {
              throw StateError('invalid probe response');
            }
            return Map<String, dynamic>.from(decoded);
          }, _emit);
        case 'stop':
          exit(0);
        default:
          throw StateError('unknown harness message');
      }
    } catch (error) {
      stderr.writeln('dart sdk adapter: $error');
      exit(2);
    }
  }
}

String _readDeclaredLevel() {
  final pubspec = File(Platform.script.resolve('../pubspec.yaml').toFilePath());
  final lines = pubspec.readAsLinesSync();
  var inAgentools = false;
  for (final line in lines) {
    if (line.trim() == 'agentools:') {
      inAgentools = true;
      continue;
    }
    if (inAgentools) {
      if (!line.startsWith(' ') && line.trim().isNotEmpty) {
        break;
      }
      final match = RegExp(r'^\s+declared_level:\s*(\S+)').firstMatch(line);
      if (match != null) {
        return match.group(1)!;
      }
    }
  }
  return 'L1';
}

void _emit(Map<String, dynamic> message) {
  stdout.writeln(jsonEncode(message));
}

import 'dart:convert';

import 'canonicalization_exception.dart';
import 'jcs_number.dart';

/// RFC 8785 JSON Canonicalization Scheme facade.
final class Canonicalizer {
  static const maxDepth = 512;

  String canonicalize(Object? value) {
    try {
      return _serializeIterative(value);
    } on CanonicalizationException {
      rethrow;
    } catch (error) {
      throw CanonicalizationException(
        'The value cannot be canonicalized as JSON.',
        error,
      );
    }
  }

  /// Canonicalizes JSON text while retaining the distinction between `{}` and
  /// `[]` and rejecting duplicate object names before Dart decodes them.
  String canonicalizeJson(String json) {
    try {
      _JsonObjectNameValidator(json).assertValid();
      final value = jsonDecode(json);
      return canonicalize(value);
    } on CanonicalizationException {
      rethrow;
    } on FormatException catch (error) {
      throw CanonicalizationException('The JSON text is invalid.', error);
    }
  }

  String _serializeIterative(Object? root) {
    final out = StringBuffer();
    final stack = <_SerializeFrame>[_ValueFrame(root, 0)];

    while (stack.isNotEmpty) {
      final frame = stack.removeLast();
      switch (frame) {
        case _TextFrame(text: final text):
          out.write(text);
        case _ValueFrame(value: final value, depth: final depth):
          if (value is List) {
            if (depth >= maxDepth) {
              throw CanonicalizationException(
                'Maximum JSON container depth exceeded.',
              );
            }
            out.write('[');
            stack.add(const _TextFrame(']'));
            for (var i = value.length - 1; i >= 0; i--) {
              stack.add(_ValueFrame(value[i], depth + 1));
              if (i > 0) {
                stack.add(const _TextFrame(','));
              }
            }
          } else if (value is Map) {
            if (depth >= maxDepth) {
              throw CanonicalizationException(
                'Maximum JSON container depth exceeded.',
              );
            }
            final members = _validatedObjectMembers(value);
            final keys = members.keys.toList()..sort(_compareUtf16CodeUnits);
            out.write('{');
            stack.add(const _TextFrame('}'));
            for (var i = keys.length - 1; i >= 0; i--) {
              final key = keys[i];
              stack.add(_ValueFrame(members[key], depth + 1));
              stack.add(_TextFrame('${_encodeJsonString(key)}:'));
              if (i > 0) {
                stack.add(const _TextFrame(','));
              }
            }
          } else if (value == null || value is bool || value is String) {
            out.write(_encodeScalar(value));
          } else if (value is int) {
            out.write(formatJcsNumber(value.toDouble()));
          } else if (value is double) {
            out.write(formatJcsNumber(value));
          } else if (value is num) {
            out.write(formatJcsNumber(value));
          } else {
            throw CanonicalizationException(
              'Only JSON values can be canonicalized.',
            );
          }
      }
    }

    return out.toString();
  }

  static Map<String, Object?> _validatedObjectMembers(
    Map<dynamic, dynamic> object,
  ) {
    final members = <String, Object?>{};
    for (final entry in object.entries) {
      final key = entry.key;
      if (key is! String) {
        throw CanonicalizationException('JSON object keys must be strings.');
      }
      members[key] = entry.value;
    }
    return members;
  }

  String _encodeScalar(Object? value) {
    if (value is String) {
      return _encodeJsonString(value);
    }
    return jsonEncode(value);
  }

  /// RFC 8785 sorts object keys by UTF-16 code units (not Unicode code points).
  static int _compareUtf16CodeUnits(String left, String right) {
    final leftUnits = left.codeUnits;
    final rightUnits = right.codeUnits;
    final limit = leftUnits.length < rightUnits.length
        ? leftUnits.length
        : rightUnits.length;
    for (var index = 0; index < limit; index++) {
      final delta = leftUnits[index] - rightUnits[index];
      if (delta != 0) {
        return delta;
      }
    }
    return leftUnits.length - rightUnits.length;
  }

  static String _encodeJsonString(String value) {
    final buffer = StringBuffer('"');
    for (final rune in value.runes) {
      if (rune >= 0xD800 && rune <= 0xDFFF) {
        throw CanonicalizationException(
          'Lone UTF-16 surrogates are not valid JSON scalars.',
        );
      }
      switch (rune) {
        case 0x22:
          buffer.write(r'\"');
        case 0x5c:
          buffer.write(r'\\');
        case 0x08:
          buffer.write(r'\b');
        case 0x0c:
          buffer.write(r'\f');
        case 0x0a:
          buffer.write(r'\n');
        case 0x0d:
          buffer.write(r'\r');
        case 0x09:
          buffer.write(r'\t');
        default:
          if (rune < 0x20) {
            buffer
              ..write(r'\u')
              ..write(rune.toRadixString(16).padLeft(4, '0'));
          } else {
            buffer.write(String.fromCharCode(rune));
          }
      }
    }
    buffer.write('"');
    return buffer.toString();
  }
}

sealed class _SerializeFrame {
  const _SerializeFrame();
}

final class _ValueFrame extends _SerializeFrame {
  const _ValueFrame(this.value, this.depth);

  final Object? value;
  final int depth;
}

final class _TextFrame extends _SerializeFrame {
  const _TextFrame(this.text);

  final String text;
}

enum _ContainerKind { object, array }

final class _ValidatorFrame {
  _ValidatorFrame.object() : kind = _ContainerKind.object, names = <String>{};

  _ValidatorFrame.array() : kind = _ContainerKind.array, names = null;

  final _ContainerKind kind;
  final Set<String>? names;
}

/// Iterative JSON validator that rejects duplicate object member names,
/// invalid escape sequences, lone surrogates, and excessive nesting depth.
final class _JsonObjectNameValidator {
  _JsonObjectNameValidator(this._json) : _length = _json.length;

  static final _numberPattern = RegExp(
    r'-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?',
  );

  final String _json;
  final int _length;
  var _offset = 0;

  void assertValid() {
    final stack = <_ValidatorFrame>[];
    var expectValue = true;
    var finished = false;

    while (!finished) {
      _skipWhitespace();
      if (expectValue) {
        if (_offset >= _length) {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        final token = _json[_offset];
        if (token == '{') {
          if (stack.length >= Canonicalizer.maxDepth) {
            throw CanonicalizationException(
              'Maximum JSON container depth exceeded.',
            );
          }
          _offset++;
          _skipWhitespace();
          if (_offset < _length && _json[_offset] == '}') {
            _offset++;
            expectValue = false;
          } else {
            final frame = _ValidatorFrame.object();
            stack.add(frame);
            final name = _parseDecodedMemberName();
            frame.names!.add(name);
            _skipWhitespace();
            if (_offset >= _length || _json[_offset] != ':') {
              throw CanonicalizationException('The JSON text is invalid.');
            }
            _offset++;
            expectValue = true;
          }
          continue;
        }
        if (token == '[') {
          if (stack.length >= Canonicalizer.maxDepth) {
            throw CanonicalizationException(
              'Maximum JSON container depth exceeded.',
            );
          }
          _offset++;
          _skipWhitespace();
          if (_offset < _length && _json[_offset] == ']') {
            _offset++;
            expectValue = false;
          } else {
            stack.add(_ValidatorFrame.array());
            expectValue = true;
          }
          continue;
        }
        if (token == '"') {
          _parseString();
        } else if (token == 't') {
          _consumeLiteral('true');
        } else if (token == 'f') {
          _consumeLiteral('false');
        } else if (token == 'n') {
          _consumeLiteral('null');
        } else if (token == '-' ||
            (token.codeUnitAt(0) >= 0x30 && token.codeUnitAt(0) <= 0x39)) {
          _parseNumber();
        } else {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        expectValue = false;
        continue;
      }

      if (stack.isEmpty) {
        finished = true;
        continue;
      }
      if (_offset >= _length) {
        throw CanonicalizationException('The JSON text is invalid.');
      }
      final frame = stack.last;
      final token = _json[_offset];
      if (frame.kind == _ContainerKind.object) {
        if (token == '}') {
          _offset++;
          stack.removeLast();
          expectValue = false;
          continue;
        }
        if (token != ',') {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        _offset++;
        _skipWhitespace();
        final name = _parseDecodedMemberName();
        if (!frame.names!.add(name)) {
          throw CanonicalizationException(
            'JSON objects with duplicate member names are not canonicalizable.',
          );
        }
        _skipWhitespace();
        if (_offset >= _length || _json[_offset] != ':') {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        _offset++;
        expectValue = true;
      } else {
        if (token == ']') {
          _offset++;
          stack.removeLast();
          expectValue = false;
          continue;
        }
        if (token != ',') {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        _offset++;
        expectValue = true;
      }
    }

    _skipWhitespace();
    if (_offset != _length) {
      throw CanonicalizationException('The JSON text is invalid.');
    }
  }

  String _parseDecodedMemberName() {
    final rawName = _parseString();
    final name = jsonDecode(rawName);
    if (name is! String) {
      throw CanonicalizationException(
        'JSON objects with duplicate member names are not canonicalizable.',
      );
    }
    return name;
  }

  String _parseString() {
    final start = _offset;
    if (_offset >= _length || _json[_offset] != '"') {
      throw CanonicalizationException('The JSON text is invalid.');
    }
    _offset++;
    while (_offset < _length) {
      final byte = _json.codeUnitAt(_offset);
      if (byte == 0x22) {
        _offset++;
        return _json.substring(start, _offset);
      }
      if (byte == 0x5c) {
        _offset++;
        if (_offset >= _length) {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        final esc = _json.codeUnitAt(_offset);
        if (esc == 0x75) {
          final unit = _readHex4(_offset + 1);
          _offset += 5;
          if (unit >= 0xD800 && unit <= 0xDBFF) {
            if (_offset + 6 > _length ||
                _json.codeUnitAt(_offset) != 0x5c ||
                _json.codeUnitAt(_offset + 1) != 0x75) {
              throw CanonicalizationException(
                'Lone UTF-16 surrogates are not valid JSON scalars.',
              );
            }
            final low = _readHex4(_offset + 2);
            if (low < 0xDC00 || low > 0xDFFF) {
              throw CanonicalizationException(
                'Lone UTF-16 surrogates are not valid JSON scalars.',
              );
            }
            _offset += 6;
          } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
            throw CanonicalizationException(
              'Lone UTF-16 surrogates are not valid JSON scalars.',
            );
          }
          continue;
        }
        if (esc != 0x22 &&
            esc != 0x5c &&
            esc != 0x2f &&
            esc != 0x62 &&
            esc != 0x66 &&
            esc != 0x6e &&
            esc != 0x72 &&
            esc != 0x74) {
          throw CanonicalizationException('The JSON text is invalid.');
        }
        _offset++;
        continue;
      }
      if (byte < 0x20) {
        throw CanonicalizationException('The JSON text is invalid.');
      }
      if (byte >= 0xD800 && byte <= 0xDBFF) {
        if (_offset + 1 >= _length) {
          throw CanonicalizationException(
            'Lone UTF-16 surrogates are not valid JSON scalars.',
          );
        }
        final low = _json.codeUnitAt(_offset + 1);
        if (low < 0xDC00 || low > 0xDFFF) {
          throw CanonicalizationException(
            'Lone UTF-16 surrogates are not valid JSON scalars.',
          );
        }
        _offset += 2;
        continue;
      }
      if (byte >= 0xDC00 && byte <= 0xDFFF) {
        throw CanonicalizationException(
          'Lone UTF-16 surrogates are not valid JSON scalars.',
        );
      }
      _offset++;
    }
    throw CanonicalizationException('The JSON text is invalid.');
  }

  int _readHex4(int start) {
    if (start + 4 > _length) {
      throw CanonicalizationException('The JSON text is invalid.');
    }
    var value = 0;
    for (var i = 0; i < 4; i++) {
      final code = _json.codeUnitAt(start + i);
      final digit = switch (code) {
        >= 0x30 && <= 0x39 => code - 0x30,
        >= 0x41 && <= 0x46 => code - 0x41 + 10,
        >= 0x61 && <= 0x66 => code - 0x61 + 10,
        _ => throw CanonicalizationException('The JSON text is invalid.'),
      };
      value = (value << 4) | digit;
    }
    return value;
  }

  void _consumeLiteral(String literal) {
    if (_offset + literal.length > _length ||
        _json.substring(_offset, _offset + literal.length) != literal) {
      throw CanonicalizationException('The JSON text is invalid.');
    }
    _offset += literal.length;
  }

  void _parseNumber() {
    final match = _numberPattern.matchAsPrefix(_json, _offset);
    if (match == null) {
      throw CanonicalizationException('The JSON text is invalid.');
    }
    _offset += match.end - match.start;
  }

  void _skipWhitespace() {
    while (_offset < _length) {
      final unit = _json.codeUnitAt(_offset);
      if (unit != 0x20 && unit != 0x0a && unit != 0x0d && unit != 0x09) {
        break;
      }
      _offset++;
    }
  }
}

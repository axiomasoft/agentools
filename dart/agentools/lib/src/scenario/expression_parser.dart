import 'dart:convert';

import 'expression_ast.dart';
import 'expression_exception.dart';
import 'expression_limits.dart';

/// SCN-13–SCN-15. Parses expressions into an AST; it never turns them into closures.
final class ExpressionParser {
  ExpressionParser({ExpressionLimits? limits})
    : _limits = limits ?? ExpressionLimits();

  static final _whitespacePattern = RegExp(r'^\s+');
  static final _operatorPattern = RegExp(r'^(?:&&|\|\||==|!=)');
  static final _punctPattern = RegExp(r'^[!()]');
  static final _referencePattern = RegExp(
    r'^\$(?:ctx\.[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*|steps\.[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)',
  );
  static final _stringPattern = RegExp(r'^"(?:[^"\\]|\\["\\/ntr])*"');
  static final _numberPattern = RegExp(r'^-?\d+(?:\.\d+)?');
  static final _wordPattern = RegExp(r'^(?:true|false|null|missing)\b');

  final ExpressionLimits _limits;

  ExpressionNode parse(String expression) {
    if (expression.runes.length > _limits.maxLength) {
      throw ExpressionException.limit(
        'expression.max_length',
        _limits.maxLength,
      );
    }

    final session = _ParseSession(_tokenize(expression), _limits);
    final tree = session.orExpression();
    if (session.peek().type != _TokenType.eof) {
      throw ExpressionException(null, 'Unexpected token in expression.');
    }
    return tree;
  }

  List<_Token> _tokenize(String input) {
    final tokens = <_Token>[];
    var offset = 0;
    while (offset < input.length) {
      final slice = input.substring(offset);
      final whitespace = _whitespacePattern.matchAsPrefix(slice);
      if (whitespace != null) {
        offset += whitespace.end;
        continue;
      }
      final operator = _operatorPattern.matchAsPrefix(slice);
      if (operator != null) {
        tokens.add(_Token(_TokenType.operator, operator.group(0)!));
        offset += operator.end;
        continue;
      }
      final punct = _punctPattern.matchAsPrefix(slice);
      if (punct != null) {
        tokens.add(_Token(_TokenType.operator, punct.group(0)!));
        offset += punct.end;
        continue;
      }
      final reference = _referencePattern.matchAsPrefix(slice);
      if (reference != null) {
        tokens.add(_Token(_TokenType.reference, reference.group(0)!));
        offset += reference.end;
        continue;
      }
      final string = _stringPattern.matchAsPrefix(slice);
      if (string != null) {
        tokens.add(_Token(_TokenType.string, string.group(0)!));
        offset += string.end;
        continue;
      }
      final number = _numberPattern.matchAsPrefix(slice);
      if (number != null) {
        tokens.add(_Token(_TokenType.number, number.group(0)!));
        offset += number.end;
        continue;
      }
      final word = _wordPattern.matchAsPrefix(slice);
      if (word != null) {
        tokens.add(_Token(_TokenType.word, word.group(0)!));
        offset += word.end;
        continue;
      }
      throw ExpressionException(
        null,
        'Expression contains a token outside the published grammar.',
      );
    }
    tokens.add(const _Token(_TokenType.eof, ''));
    return tokens;
  }
}

final class _ParseSession {
  _ParseSession(this._tokens, this._limits);

  final List<_Token> _tokens;
  final ExpressionLimits _limits;
  var _position = 0;
  var _parseDepth = 0;

  ExpressionNode orExpression() {
    var node = andExpression();
    while (_take('||')) {
      node = BinaryNode(operator: '||', left: node, right: andExpression());
    }
    return node;
  }

  ExpressionNode andExpression() {
    var node = _notExpression();
    while (_take('&&')) {
      node = BinaryNode(operator: '&&', left: node, right: _notExpression());
    }
    return node;
  }

  ExpressionNode _notExpression() {
    if (_take('!')) {
      _parseDepth++;
      if (_parseDepth > _limits.maxDepth) {
        throw ExpressionException.limit(
          'expression.max_depth',
          _limits.maxDepth,
        );
      }
      final operand = _notExpression();
      _parseDepth--;
      return NotNode(operand);
    }
    final node = _primary();
    if (_take('==')) {
      return BinaryNode(operator: '==', left: node, right: _primary());
    }
    if (_take('!=')) {
      return BinaryNode(operator: '!=', left: node, right: _primary());
    }
    return node;
  }

  ExpressionNode _primary() {
    if (_take('(')) {
      _parseDepth++;
      if (_parseDepth > _limits.maxDepth) {
        throw ExpressionException.limit(
          'expression.max_depth',
          _limits.maxDepth,
        );
      }
      final node = orExpression();
      _expect(')');
      _parseDepth--;
      return node;
    }

    final token = peek();
    switch (token.type) {
      case _TokenType.reference:
        _position++;
        return ReferenceNode(token.value);
      case _TokenType.word:
        if (token.value == 'missing') {
          _position++;
          _expect('(');
          final reference = peek();
          if (reference.type != _TokenType.reference) {
            throw ExpressionException(
              null,
              'missing() accepts exactly one rooted reference.',
            );
          }
          _position++;
          _expect(')');
          return MissingNode(reference.value);
        }
        if (token.value == 'true' ||
            token.value == 'false' ||
            token.value == 'null') {
          _position++;
          return LiteralNode(switch (token.value) {
            'true' => true,
            'false' => false,
            _ => null,
          });
        }
        throw ExpressionException(null, 'Expected a primary expression.');
      case _TokenType.string:
        _position++;
        return LiteralNode(jsonDecode(token.value));
      case _TokenType.number:
        _position++;
        if (token.value.contains('.')) {
          return LiteralNode(double.parse(token.value));
        }
        final integer = int.tryParse(token.value);
        if (integer == null) {
          throw ExpressionException(
            null,
            'Integer literal is outside the supported range.',
          );
        }
        return LiteralNode(integer);
      default:
        throw ExpressionException(null, 'Expected a primary expression.');
    }
  }

  _Token peek() => _tokens[_position];

  bool _take(String value) {
    if (peek().value != value) {
      return false;
    }
    _position++;
    return true;
  }

  void _expect(String value) {
    if (!_take(value)) {
      throw ExpressionException(null, 'Expected $value.');
    }
  }
}

enum _TokenType { operator, reference, string, number, word, eof }

final class _Token {
  const _Token(this.type, this.value);

  final _TokenType type;
  final String value;
}

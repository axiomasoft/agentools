import 'dart:convert';
import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:test/test.dart';

void main() {
  // SCN-13, SCN-14; E1–E12 are interpreted from an AST without dynamic evaluation.
  test('evaluates the published control points', () {
    final context = {
      'today': '2026-08-03',
      'tenant': 'acme',
      'flag': true,
      'draft': {'status': 'ready', 'items': 3, 'parent': null},
    };
    final steps = {
      'extract': {'text': '…', 'confidence': 0.9, 'ok': true},
      'clarify': {'answered': false},
    };
    final evaluator = ExpressionEvaluator();

    expect(
      evaluator.evaluate(r'$ctx.today == "2026-08-03"', context, steps),
      isTrue,
    );
    expect(
      evaluator.evaluate(r'$steps.extract.confidence == 0.9', context, steps),
      isTrue,
    );
    expect(
      evaluator.evaluate(
        r'(missing($steps.review.done) || $ctx.flag) && !$steps.clarify.answered',
        context,
        steps,
      ),
      isTrue,
    );
    expect(evaluator.evaluate(r'$ctx.today == 2026', context, steps), isFalse);
    expect(
      evaluator.evaluate(r'missing($ctx.draft.parent)', context, steps),
      isFalse,
    );
  });

  // Expression schema §3: numbers compare by value, never across types.
  test('compares numbers by value and other types strictly', () {
    final evaluator = ExpressionEvaluator();
    final context = {'whole': 1, 'fraction': 0.9, 'text': '1'};

    expect(evaluator.evaluate(r'$ctx.whole == 1.0', context), isTrue);
    expect(evaluator.evaluate(r'$ctx.fraction == 0.90', context), isTrue);
    expect(evaluator.evaluate(r'$ctx.text == 1', context), isFalse);
    expect(evaluator.evaluate(r'$ctx.whole != "1"', context), isTrue);
  });

  // An integer literal outside the 64-bit range is a syntax error, as in PHP.
  test('rejects an out-of-range integer literal with a typed error', () {
    final evaluator = ExpressionEvaluator();

    expect(
      () => evaluator.evaluate(r'$ctx.n == 9223372036854775808', {'n': 1}),
      throwsA(isA<ExpressionException>()),
    );
    expect(
      evaluator.evaluate(r'$ctx.n == -9223372036854775808', {'n': -1}),
      isFalse,
    );
  });

  test('shared collection comparisons are type errors', () {
    final cases =
        jsonDecode(
              File(
                '../../conformance/tests/fixtures/expression-collections.json',
              ).readAsStringSync(),
            )
            as List;
    for (final item in cases.cast<Map<String, dynamic>>()) {
      expect(
        () => ExpressionEvaluator().evaluate(
          item['expression'] as String,
          item['context'] as Map<String, dynamic>,
        ),
        throwsA(
          isA<ExpressionException>().having(
            (e) => e.message,
            'message',
            contains('scalar'),
          ),
        ),
      );
    }
  });

  test('matches the shared numeric expression cases', () {
    final fixture = File(
      '../../conformance/tests/fixtures/expression-numbers.json',
    );
    final cases = jsonDecode(fixture.readAsStringSync()) as List<Object?>;
    final evaluator = ExpressionEvaluator();
    for (final example in cases) {
      switch (example) {
        case [final String expression, final bool expected]:
          expect(
            evaluator.evaluate(expression, {}),
            expected,
            reason: expression,
          );
        case [final String expression, 'range-error']:
          expect(
            () => evaluator.evaluate(expression, {}),
            throwsA(
              isA<ExpressionException>().having(
                (e) => e.limitName,
                'limitName',
                isNull,
              ),
            ),
            reason: expression,
          );
        default:
          fail('Invalid numeric expression fixture: $example');
      }
    }
  });

  // SCN-15 / E15: host-code-shaped input is rejected by the grammar before evaluation.
  test('rejects host code syntax', () {
    expect(
      () => ExpressionEvaluator().evaluate(r'$ctx.today == exec("id")', {
        'today': '2026-08-03',
      }),
      throwsA(isA<ExpressionException>()),
    );
  });

  // SCN-16: parse depth above the published limit reports expression.max_depth.
  test('names the exceeded depth limit', () {
    try {
      ExpressionEvaluator().evaluate('${'(' * 33}true${')' * 33}', {});
      fail('Expected depth limit failure.');
    } on ExpressionException catch (error) {
      expect(error.limitName, 'expression.max_depth');
    }
  });

  // SCN-17: expression length above the published limit reports expression.max_length.
  test('names the exceeded length limit', () {
    final evaluator = ExpressionEvaluator(
      limits: ExpressionLimits(maxLength: 10),
    );
    final longLiteral = 'A' * 11;
    try {
      evaluator.evaluate('\$ctx.flag == "$longLiteral"', {'flag': true});
      fail('Expected length limit failure.');
    } on ExpressionException catch (error) {
      expect(error.limitName, 'expression.max_length');
    }
  });

  // SCN-18: projected collection size above the published limit reports expression.max_collection_size.
  test('names the exceeded collection limit', () {
    final evaluator = ExpressionEvaluator(
      limits: ExpressionLimits(maxCollectionSize: 3),
    );
    try {
      evaluator.evaluate(r'$ctx.items == null', {
        'items': [0, 1, 2, 3],
      });
      fail('Expected collection limit failure.');
    } on ExpressionException catch (error) {
      expect(error.limitName, 'expression.max_collection_size');
    }
  });

  // SCN-19: visited AST nodes above the published limit reports expression.max_visited_nodes.
  test('names the exceeded visited nodes limit', () {
    final evaluator = ExpressionEvaluator(
      limits: ExpressionLimits(maxVisitedNodes: 3),
    );
    try {
      evaluator.evaluate('(true && true && true && true)', {});
      fail('Expected visited-node limit failure.');
    } on ExpressionException catch (error) {
      expect(error.limitName, 'expression.max_visited_nodes');
    }
  });
}

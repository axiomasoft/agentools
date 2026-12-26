<?php

declare(strict_types=1);

namespace AgenTools\Tests\Scenario;

use AgenTools\Scenario\ExpressionEvaluator;
use AgenTools\Scenario\ExpressionException;
use AgenTools\Scenario\ExpressionLimits;
use PHPUnit\Framework\TestCase;

final class ExpressionEvaluatorTest extends TestCase
{
    /** SCN-13, SCN-14; E1–E12 are interpreted from an AST without PHP evaluation. */
    public function testItEvaluatesThePublishedControlPoints(): void
    {
        $context = ['today' => '2026-08-03', 'tenant' => 'acme', 'flag' => true, 'draft' => ['status' => 'ready', 'items' => 3, 'parent' => null]];
        $steps = ['extract' => ['text' => '…', 'confidence' => 0.9, 'ok' => true], 'clarify' => ['answered' => false]];
        $evaluator = new ExpressionEvaluator();

        self::assertTrue($evaluator->evaluate('$ctx.today == "2026-08-03"', $context, $steps));
        self::assertTrue($evaluator->evaluate('$steps.extract.confidence == 0.9', $context, $steps));
        self::assertTrue($evaluator->evaluate('(missing($steps.review.done) || $ctx.flag) && !$steps.clarify.answered', $context, $steps));
        self::assertFalse($evaluator->evaluate('$ctx.today == 2026', $context, $steps));
        self::assertFalse($evaluator->evaluate('missing($ctx.draft.parent)', $context, $steps));
    }

    public function testIntegerLiteralsOutsideTheInt64RangeAreRejectedInsteadOfClamped(): void
    {
        $evaluator = new ExpressionEvaluator();
        $context = ['max' => PHP_INT_MAX, 'min' => PHP_INT_MIN, 'seven' => 7];

        self::assertTrue($evaluator->evaluate('$ctx.max == 9223372036854775807', $context));
        self::assertTrue($evaluator->evaluate('$ctx.min == -9223372036854775808', $context));
        self::assertTrue($evaluator->evaluate('$ctx.seven == 007', $context));
        foreach (['9223372036854775808', '-9223372036854775809', '99999999999999999999'] as $literal) {
            try {
                $evaluator->evaluate('$ctx.max == ' . $literal, $context);
                self::fail($literal . ' was accepted');
            } catch (ExpressionException $exception) {
                self::assertNull($exception->limitName);
            }
        }
    }

    public function testNumbersCompareByValueWithoutCoercingOtherTypes(): void
    {
        $evaluator = new ExpressionEvaluator();

        self::assertTrue($evaluator->evaluate('$ctx.whole == 1.0', ['whole' => 1]));
        self::assertTrue($evaluator->evaluate('$ctx.one == 1', ['one' => 1.0]));
        self::assertTrue($evaluator->evaluate('$ctx.n == 0.90', ['n' => 0.9]));
        self::assertFalse($evaluator->evaluate('$ctx.whole != 1.0', ['whole' => 1]));
        self::assertFalse($evaluator->evaluate('$ctx.flag == 1', ['flag' => true]));
        self::assertFalse($evaluator->evaluate('$ctx.text == 1', ['text' => '1']));
        self::assertFalse($evaluator->evaluate('$ctx.zero == false', ['zero' => 0]));
        self::assertFalse($evaluator->evaluate('$ctx.zero == null', ['zero' => 0]));
    }

    public function testSharedCollectionComparisonsAreTypeErrors(): void
    {
        $json = file_get_contents(dirname(__DIR__, 3) . '/conformance/tests/fixtures/expression-collections.json');
        self::assertIsString($json);
        /** @var list<array{expression: string, context: array<string, mixed>}> $cases */
        $cases = json_decode($json, true, flags: JSON_THROW_ON_ERROR);
        foreach ($cases as $case) {
            try {
                (new ExpressionEvaluator())->evaluate($case['expression'], $case['context']);
                self::fail('Expected scalar operands for ' . $case['expression']);
            } catch (ExpressionException $error) {
                self::assertNull($error->limitName);
                self::assertStringContainsString('scalar', $error->getMessage());
            }
        }
    }

    public function testSharedNumericExpressions(): void
    {
        $path = dirname(__DIR__, 3) . '/conformance/tests/fixtures/expression-numbers.json';
        $json = file_get_contents($path);
        self::assertIsString($json);
        $cases = json_decode($json, true, flags: JSON_THROW_ON_ERROR);
        self::assertIsArray($cases);
        $evaluator = new ExpressionEvaluator();
        foreach ($cases as $case) {
            self::assertIsArray($case);
            [$expression, $expected] = $case;
            self::assertIsString($expression);
            try {
                $actual = $evaluator->evaluate($expression, []);
            } catch (ExpressionException $error) {
                self::assertNull($error->limitName, $expression);
                $actual = 'range-error';
            }
            self::assertSame($expected, $actual, $expression);
        }
    }

    /** SCN-15 / E15: host-code-shaped input is rejected by the grammar before evaluation. */
    public function testItRejectsHostCodeSyntax(): void
    {
        $this->expectException(ExpressionException::class);
        (new ExpressionEvaluator())->evaluate('$ctx.today == exec("id")', ['today' => '2026-08-03']);
    }

    /** SCN-16: parse depth above the published limit reports expression.max_depth. */
    public function testItNamesTheExceededDepthLimit(): void
    {
        try {
            (new ExpressionEvaluator())->evaluate(str_repeat('(', 33) . 'true' . str_repeat(')', 33), []);
            self::fail('Expected depth limit failure.');
        } catch (ExpressionException $error) {
            self::assertSame('expression.max_depth', $error->limitName);
        }
    }

    /** SCN-17: expression length above the published limit reports expression.max_length. */
    public function testItNamesTheExceededLengthLimit(): void
    {
        $evaluator = new ExpressionEvaluator(new ExpressionLimits(maxLength: 10));
        try {
            $evaluator->evaluate('$ctx.flag == "'.str_repeat('A', 11).'"', ['flag' => true]);
            self::fail('Expected length limit failure.');
        } catch (ExpressionException $error) {
            self::assertSame('expression.max_length', $error->limitName);
        }
    }

    /** SCN-18: projected collection size above the published limit reports expression.max_collection_size. */
    public function testItNamesTheExceededCollectionLimit(): void
    {
        $evaluator = new ExpressionEvaluator(new ExpressionLimits(maxCollectionSize: 3));
        $context = ['items' => [0, 1, 2, 3]];
        try {
            $evaluator->evaluate('$ctx.items == null', $context);
            self::fail('Expected collection limit failure.');
        } catch (ExpressionException $error) {
            self::assertSame('expression.max_collection_size', $error->limitName);
        }
    }

    /** SCN-19: visited AST nodes above the published limit reports expression.max_visited_nodes. */
    public function testItNamesTheExceededVisitedNodesLimit(): void
    {
        $evaluator = new ExpressionEvaluator(new ExpressionLimits(maxVisitedNodes: 3));
        try {
            $evaluator->evaluate('(true && true && true && true)', []);
            self::fail('Expected visited-node limit failure.');
        } catch (ExpressionException $error) {
            self::assertSame('expression.max_visited_nodes', $error->limitName);
        }
    }

    public function testUnaryNotRespectsMaxDepthAndEvaluatorIsReusable(): void
    {
        $evaluator = new ExpressionEvaluator(new ExpressionLimits(maxDepth: 4));
        self::assertTrue($evaluator->evaluate('!!!!true', []));
        try {
            $evaluator->evaluate('!!!!!true', []);
            self::fail('Expected unary ! to enforce expression.max_depth.');
        } catch (ExpressionException $error) {
            self::assertSame('expression.max_depth', $error->limitName);
        }
        // Subsequent call on the same instance succeeds with clean state.
        self::assertFalse($evaluator->evaluate('!true', []));
    }
}

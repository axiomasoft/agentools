<?php

declare(strict_types=1);

namespace AgenTools\Scenario;

/**
 * SCN-13–SCN-19. This is deliberately a parser plus a tree walker: it never
 * turns an expression into PHP code, a closure, or another executable form.
 *
 * The evaluator itself holds no mutable per-call state and is safe to reuse
 * across concurrent or nested invocations.
 */
final class ExpressionEvaluator
{
    public function __construct(private readonly ExpressionLimits $limits = new ExpressionLimits())
    {
    }

    /**
     * @param array<string, mixed> $context
     * @param array<string, array<string, mixed>> $steps
     */
    public function evaluate(string $expression, array $context, array $steps = []): mixed
    {
        if (mb_strlen($expression, 'UTF-8') > $this->limits->maxLength) {
            throw ExpressionException::limit('expression.max_length', $this->limits->maxLength);
        }

        $tokens = $this->tokenize($expression);
        $position = 0;
        $parseDepth = 0;
        $visited = 0;
        $tree = $this->orExpression($tokens, $position, $parseDepth);
        if ($this->peek($tokens, $position)['type'] !== 'eof') {
            throw new ExpressionException(null, 'Unexpected token in expression.');
        }

        return $this->walk($tree, $context, $steps, $visited);
    }

    /** @return list<array{type: string, value: string}> */
    private function tokenize(string $input): array
    {
        $tokens = [];
        $offset = 0;
        $length = strlen($input);
        while ($offset < $length) {
            if (preg_match('/\G\s+/A', $input, $match, 0, $offset) === 1) {
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G(?:&&|\|\||==|!=)/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'operator', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G[!()]/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'operator', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G\$(?:ctx\.[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*|steps\.[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'reference', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G"(?:[^"\\\\]|\\["\\\\\/ntr])*"/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'string', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G-?\d+(?:\.\d+)?/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'number', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            if (preg_match('/\G(?:true|false|null|missing)\b/A', $input, $match, 0, $offset) === 1) {
                $tokens[] = ['type' => 'word', 'value' => $match[0]];
                $offset += strlen($match[0]);
                continue;
            }
            throw new ExpressionException(null, 'Expression contains a token outside the published grammar.');
        }
        $tokens[] = ['type' => 'eof', 'value' => ''];
        return $tokens;
    }

    /**
     * @param list<array{type: string, value: string}> $tokens
     * @return array<string, mixed>
     */
    private function orExpression(array $tokens, int &$position, int &$parseDepth): array
    {
        $node = $this->andExpression($tokens, $position, $parseDepth);
        while ($this->take($tokens, $position, '||')) {
            $node = ['kind' => 'binary', 'operator' => '||', 'left' => $node, 'right' => $this->andExpression($tokens, $position, $parseDepth)];
        }
        return $node;
    }

    /**
     * @param list<array{type: string, value: string}> $tokens
     * @return array<string, mixed>
     */
    private function andExpression(array $tokens, int &$position, int &$parseDepth): array
    {
        $node = $this->notExpression($tokens, $position, $parseDepth);
        while ($this->take($tokens, $position, '&&')) {
            $node = ['kind' => 'binary', 'operator' => '&&', 'left' => $node, 'right' => $this->notExpression($tokens, $position, $parseDepth)];
        }
        return $node;
    }

    /**
     * @param list<array{type: string, value: string}> $tokens
     * @return array<string, mixed>
     */
    private function notExpression(array $tokens, int &$position, int &$parseDepth): array
    {
        if ($this->take($tokens, $position, '!')) {
            if (++$parseDepth > $this->limits->maxDepth) {
                throw ExpressionException::limit('expression.max_depth', $this->limits->maxDepth);
            }
            $operand = $this->notExpression($tokens, $position, $parseDepth);
            --$parseDepth;
            return ['kind' => 'not', 'operand' => $operand];
        }
        $node = $this->primary($tokens, $position, $parseDepth);
        if ($this->take($tokens, $position, '==')) {
            return ['kind' => 'binary', 'operator' => '==', 'left' => $node, 'right' => $this->primary($tokens, $position, $parseDepth)];
        }
        if ($this->take($tokens, $position, '!=')) {
            return ['kind' => 'binary', 'operator' => '!=', 'left' => $node, 'right' => $this->primary($tokens, $position, $parseDepth)];
        }
        return $node;
    }

    /**
     * @param list<array{type: string, value: string}> $tokens
     * @return array<string, mixed>
     */
    private function primary(array $tokens, int &$position, int &$parseDepth): array
    {
        if ($this->take($tokens, $position, '(')) {
            if (++$parseDepth > $this->limits->maxDepth) {
                throw ExpressionException::limit('expression.max_depth', $this->limits->maxDepth);
            }
            $node = $this->orExpression($tokens, $position, $parseDepth);
            $this->expect($tokens, $position, ')');
            --$parseDepth;
            return $node;
        }
        $token = $this->peek($tokens, $position);
        if ($token['type'] === 'reference') {
            ++$position;
            return ['kind' => 'reference', 'value' => $token['value']];
        }
        if ($token['type'] === 'word' && $token['value'] === 'missing') {
            ++$position;
            $this->expect($tokens, $position, '(');
            $reference = $this->peek($tokens, $position);
            if ($reference['type'] !== 'reference') {
                throw new ExpressionException(null, 'missing() accepts exactly one rooted reference.');
            }
            ++$position;
            $this->expect($tokens, $position, ')');
            return ['kind' => 'missing', 'value' => $reference['value']];
        }
        if ($token['type'] === 'string') {
            ++$position;
            $decoded = json_decode($token['value'], true, 512, JSON_THROW_ON_ERROR);
            return ['kind' => 'literal', 'value' => $decoded];
        }
        if ($token['type'] === 'number') {
            ++$position;
            return ['kind' => 'literal', 'value' => str_contains($token['value'], '.') ? (float) $token['value'] : self::integerLiteral($token['value'])];
        }
        if ($token['type'] === 'word' && in_array($token['value'], ['true', 'false', 'null'], true)) {
            ++$position;
            return ['kind' => 'literal', 'value' => match ($token['value']) { 'true' => true, 'false' => false, default => null }];
        }
        throw new ExpressionException(null, 'Expected a primary expression.');
    }

    /**
     * @param array<string, mixed> $node
     * @param array<string, mixed> $context
     * @param array<string, array<string, mixed>> $steps
     */
    private function walk(array $node, array $context, array $steps, int &$visited): mixed
    {
        if (++$visited > $this->limits->maxVisitedNodes) {
            throw ExpressionException::limit('expression.max_visited_nodes', $this->limits->maxVisitedNodes);
        }
        $kind = $this->nodeString($node, 'kind');
        return match ($kind) {
            'literal' => $node['value'] ?? null,
            'reference' => $this->resolve($this->nodeString($node, 'value'), $context, $steps, false),
            'missing' => !$this->exists($this->nodeString($node, 'value'), $context, $steps),
            'not' => !$this->boolean($this->walk($this->nodeArray($node, 'operand'), $context, $steps, $visited)),
            'binary' => $this->binary($node, $context, $steps, $visited),
            default => throw new \LogicException('Unknown expression AST node.'),
        };
    }

    /**
     * @param array<string, mixed> $node
     * @param array<string, mixed> $context
     * @param array<string, array<string, mixed>> $steps
     */
    private function binary(array $node, array $context, array $steps, int &$visited): mixed
    {
        $left = $this->walk($this->nodeArray($node, 'left'), $context, $steps, $visited);
        $right = function () use ($node, $context, $steps, &$visited): mixed {
            return $this->walk($this->nodeArray($node, 'right'), $context, $steps, $visited);
        };
        return match ($this->nodeString($node, 'operator')) {
            '&&' => $this->boolean($left) ? $this->boolean($right()) : false,
            '||' => $this->boolean($left) ? true : $this->boolean($right()),
            '==' => self::valuesEqual($left, $right()),
            '!=' => !self::valuesEqual($left, $right()),
            default => throw new \LogicException('Unknown expression operator.'),
        };
    }

    private static function valuesEqual(mixed $left, mixed $right): bool
    {
        if (is_array($left) || is_object($left) || is_array($right) || is_object($right)) {
            throw new ExpressionException(null, 'Equality operators require scalar operands or null.');
        }
        if (is_int($left) && is_float($right)) {
            return self::integerEqualsFloat($left, $right);
        }
        if (is_float($left) && is_int($right)) {
            return self::integerEqualsFloat($right, $left);
        }

        return $left === $right;
    }

    private static function integerEqualsFloat(int $integer, float $number): bool
    {
        // The upper bound is exclusive because PHP_INT_MAX rounds up as a float.
        // Check both directions to reject fractional and rounded integer values.
        return $number >= PHP_INT_MIN && $number < -(float) PHP_INT_MIN
            && (int) $number === $integer && (float) $integer === $number;
    }

    private function boolean(mixed $value): bool
    {
        if (!is_bool($value)) {
            throw new ExpressionException(null, 'Logical operators accept only boolean operands.');
        }
        return $value;
    }

    /**
     * @param array<string, mixed> $context
     * @param array<string, array<string, mixed>> $steps
     */
    private function resolve(string $reference, array $context, array $steps, bool $allowMissing): mixed
    {
        $parts = explode('.', substr($reference, 1));
        $root = array_shift($parts);
        $value = $root === 'ctx' ? $context : ($steps[array_shift($parts) ?? ''] ?? null);
        foreach ($parts as $part) {
            if (!is_array($value) || !array_key_exists($part, $value)) {
                if ($allowMissing) {
                    return null;
                }
                throw new ExpressionException(null, "Missing path {$reference}.");
            }
            $value = $value[$part];
        }
        if (is_array($value) && count($value) > $this->limits->maxCollectionSize) {
            throw ExpressionException::limit('expression.max_collection_size', $this->limits->maxCollectionSize);
        }
        return $value;
    }

    /**
     * @param array<string, mixed> $context
     * @param array<string, array<string, mixed>> $steps
     */
    private function exists(string $reference, array $context, array $steps): bool
    {
        $parts = explode('.', substr($reference, 1));
        $root = array_shift($parts);
        if ($root === 'ctx') {
            $value = $context;
        } else {
            $step = array_shift($parts);
            if ($step === null || !array_key_exists($step, $steps)) {
                return false;
            }
            $value = $steps[$step];
        }
        foreach ($parts as $part) {
            if (!is_array($value) || !array_key_exists($part, $value)) {
                return false;
            }
            $value = $value[$part];
        }
        return true;
    }

    /** @param array<string, mixed> $node */
    private function nodeString(array $node, string $key): string
    {
        if (!is_string($node[$key] ?? null)) {
            throw new \LogicException("Expression AST node requires string {$key}.");
        }
        return $node[$key];
    }

    /**
     * @param array<string, mixed> $node
     * @return array<string, mixed>
     */
    private function nodeArray(array $node, string $key): array
    {
        if (!is_array($node[$key] ?? null)) {
            throw new \LogicException("Expression AST node requires child {$key}.");
        }
        $child = [];
        foreach ($node[$key] as $childKey => $childValue) {
            if (!is_string($childKey)) {
                throw new \LogicException('Expression AST node keys must be strings.');
            }
            $child[$childKey] = $childValue;
        }
        return $child;
    }

    /**
     * @param list<array{type: string, value: string}> $tokens
     * @return array{type: string, value: string}
     */
    private function peek(array $tokens, int $position): array
    {
        return $tokens[$position];
    }

    /** @param list<array{type: string, value: string}> $tokens */
    private function take(array $tokens, int &$position, string $value): bool
    {
        if ($tokens[$position]['value'] !== $value) {
            return false;
        }
        ++$position;
        return true;
    }

    /** @param list<array{type: string, value: string}> $tokens */
    private function expect(array $tokens, int &$position, string $value): void
    {
        if (!$this->take($tokens, $position, $value)) {
            throw new ExpressionException(null, "Expected {$value}.");
        }
    }

    /** An integer literal outside the 64-bit range is a syntax error, not a silently clamped value. */
    private static function integerLiteral(string $literal): int
    {
        $negative = str_starts_with($literal, '-');
        $digits = ltrim($negative ? substr($literal, 1) : $literal, '0');
        $value = filter_var(($negative ? '-' : '') . ($digits === '' ? '0' : $digits), FILTER_VALIDATE_INT);
        if (!is_int($value)) {
            throw new ExpressionException(null, 'Integer literal is outside the supported range.');
        }
        return $value;
    }
}

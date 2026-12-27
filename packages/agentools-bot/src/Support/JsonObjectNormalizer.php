<?php

declare(strict_types=1);

namespace AgenTools\Bot\Support;

use InvalidArgumentException;
use stdClass;

/**
 * Iterative, depth-bounded converter turning decoded JSON stdClass trees into PHP arrays.
 */
final class JsonObjectNormalizer
{
    public const int DEFAULT_MAX_DEPTH = 64;

    public static function toArray(mixed $root, int $maxDepth = self::DEFAULT_MAX_DEPTH): mixed
    {
        /** @var list<array{kind: 'array'|'object', items: list<array{key: int|string, value: mixed}>, index: int, out: array<int|string, mixed>}> $stack */
        $stack = [];
        $current = $root;
        $descending = true;

        while (true) {
            if ($descending) {
                if ($current instanceof stdClass) {
                    if (count($stack) >= $maxDepth) {
                        throw new InvalidArgumentException('json_depth_exceeded');
                    }
                    $items = [];
                    foreach (get_object_vars($current) as $k => $v) {
                        $items[] = ['key' => (string) $k, 'value' => $v];
                    }
                    if ($items === []) {
                        $current = [];
                        $descending = false;
                        continue;
                    }
                    $stack[] = ['kind' => 'object', 'items' => $items, 'index' => 0, 'out' => []];
                    $current = $items[0]['value'];
                    continue;
                }
                if (is_array($current)) {
                    if (count($stack) >= $maxDepth) {
                        throw new InvalidArgumentException('json_depth_exceeded');
                    }
                    if ($current === []) {
                        $descending = false;
                        continue;
                    }
                    $items = [];
                    foreach ($current as $k => $v) {
                        $items[] = ['key' => $k, 'value' => $v];
                    }
                    $stack[] = ['kind' => 'array', 'items' => $items, 'index' => 0, 'out' => []];
                    $current = $items[0]['value'];
                    continue;
                }
                $descending = false;
                continue;
            }

            if ($stack === []) {
                return $current;
            }

            $topIndex = array_key_last($stack);
            $idx = $stack[$topIndex]['index'];
            $key = $stack[$topIndex]['items'][$idx]['key'];
            $stack[$topIndex]['out'][$key] = $current;

            $nextIdx = $idx + 1;
            if ($nextIdx < count($stack[$topIndex]['items'])) {
                $stack[$topIndex]['index'] = $nextIdx;
                $current = $stack[$topIndex]['items'][$nextIdx]['value'];
                $descending = true;
                continue;
            }

            $frame = array_pop($stack);
            $current = $frame['out'];
        }
    }
}

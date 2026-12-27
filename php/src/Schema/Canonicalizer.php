<?php

declare(strict_types=1);

namespace AgenTools\Schema;

/**
 * RFC 8785 JSON Canonicalization Scheme facade.
 *
 * PHP arrays cannot express an empty JSON object. Pass an stdClass where that
 * distinction matters, or use canonicalizeJson() for received JSON text.
 */
final class Canonicalizer
{
    public const MAX_DEPTH = 512;

    public function canonicalize(mixed $value): string
    {
        try {
            return $this->serialize($value);
        } catch (CanonicalizationException $exception) {
            throw $exception;
        } catch (\Throwable $exception) {
            throw new CanonicalizationException('The value cannot be canonicalized as JSON.', previous: $exception);
        }
    }

    /**
     * Canonicalizes JSON text while retaining the JSON distinction between {}
     * and [] and rejecting duplicate object names before PHP decodes them.
     */
    public function canonicalizeJson(string $json): string
    {
        try {
            (new JsonObjectNameValidator($json))->assertValid();
            $value = json_decode($json, false, self::MAX_DEPTH + 1, JSON_THROW_ON_ERROR);
        } catch (CanonicalizationException $exception) {
            throw $exception;
        } catch (\JsonException $exception) {
            throw new CanonicalizationException('The JSON text is invalid.', previous: $exception);
        }

        return $this->canonicalize($value);
    }

    /**
     * Decodes JSON without collapsing {} into [] or numeric-key objects into
     * arrays. Those collapses make a later canonicalize() differ from the
     * stored bytes, so an idempotent replay would return a different body.
     */
    public function decodePreserving(string $json): mixed
    {
        $value = json_decode($json, false, self::MAX_DEPTH + 1, JSON_THROW_ON_ERROR);

        return $this->preserveJsonValue($value);
    }

    private function preserveJsonValue(mixed $root): mixed
    {
        /** @var list<array{kind: 'array'|'object', items: list<array{key: int|string, value: mixed}>, index: int, out: array<int|string, mixed>}> $stack */
        $stack = [];
        $current = $root;
        $descending = true;

        while (true) {
            if ($descending) {
                if ($current instanceof \stdClass) {
                    if (count($stack) >= self::MAX_DEPTH) {
                        throw new CanonicalizationException('Maximum JSON container depth exceeded.');
                    }
                    $items = [];
                    foreach (get_object_vars($current) as $key => $item) {
                        $items[] = ['key' => $key, 'value' => $item];
                    }
                    if ($items === []) {
                        $current = new \stdClass();
                        $descending = false;
                        continue;
                    }
                    $stack[] = ['kind' => 'object', 'items' => $items, 'index' => 0, 'out' => []];
                    $current = $items[0]['value'];
                    continue;
                }
                if (is_array($current)) {
                    if (count($stack) >= self::MAX_DEPTH) {
                        throw new CanonicalizationException('Maximum JSON container depth exceeded.');
                    }
                    if ($current === []) {
                        $descending = false;
                        continue;
                    }
                    $items = [];
                    foreach ($current as $item) {
                        $items[] = ['key' => 0, 'value' => $item];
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
            if ($stack[$topIndex]['kind'] === 'object') {
                $stack[$topIndex]['out'][$stack[$topIndex]['items'][$idx]['key']] = $current;
            } else {
                $stack[$topIndex]['out'][] = $current;
            }
            $nextIdx = $idx + 1;
            if ($nextIdx < count($stack[$topIndex]['items'])) {
                $stack[$topIndex]['index'] = $nextIdx;
                $current = $stack[$topIndex]['items'][$nextIdx]['value'];
                $descending = true;
                continue;
            }

            $frame = array_pop($stack);
            if ($frame['kind'] === 'object') {
                $converted = $frame['out'];
                if (!array_is_list($converted)) {
                    $current = $converted;
                } else {
                    $object = new \stdClass();
                    foreach ($converted as $key => $item) {
                        $object->{(string) $key} = $item;
                    }
                    $current = $object;
                }
            } else {
                $current = $frame['out'];
            }
        }
    }

    private function serialize(mixed $root): string
    {
        /** @var list<array{kind: 'array'|'object', entries: list<array{key: string, value: mixed}>, index: int, parts: list<string>}> $stack */
        $stack = [];
        $current = $root;
        $descending = true;
        $encoded = '';

        while (true) {
            if ($descending) {
                if (is_array($current) || $current instanceof \stdClass) {
                    if (count($stack) >= self::MAX_DEPTH) {
                        throw new CanonicalizationException('Maximum JSON container depth exceeded.');
                    }
                    if (is_array($current) && array_is_list($current)) {
                        if ($current === []) {
                            $encoded = '[]';
                            $descending = false;
                            continue;
                        }
                        $entries = [];
                        foreach ($current as $item) {
                            $entries[] = ['key' => '', 'value' => $item];
                        }
                        $stack[] = ['kind' => 'array', 'entries' => $entries, 'index' => 0, 'parts' => []];
                        $current = $entries[0]['value'];
                        continue;
                    }

                    $object = $current instanceof \stdClass ? get_object_vars($current) : $current;
                    $members = $this->sortObjectMembers($object);
                    if ($members === []) {
                        $encoded = '{}';
                        $descending = false;
                        continue;
                    }
                    $entries = [];
                    foreach ($members as $key => $item) {
                        $entries[] = ['key' => (string) $key, 'value' => $item];
                    }
                    $stack[] = ['kind' => 'object', 'entries' => $entries, 'index' => 0, 'parts' => []];
                    $current = $entries[0]['value'];
                    continue;
                }

                if ($current === null || is_bool($current) || is_string($current)) {
                    $encoded = $this->encodeScalar($current);
                } elseif (is_int($current) || is_float($current)) {
                    $encoded = $this->formatNumber((float) $current);
                } else {
                    throw new CanonicalizationException('Only JSON values can be canonicalized.');
                }
                $descending = false;
                continue;
            }

            if ($stack === []) {
                return $encoded;
            }

            $topIndex = array_key_last($stack);
            $idx = $stack[$topIndex]['index'];
            if ($stack[$topIndex]['kind'] === 'object') {
                $key = $stack[$topIndex]['entries'][$idx]['key'];
                $stack[$topIndex]['parts'][] = $this->encodeScalar($key) . ':' . $encoded;
            } else {
                $stack[$topIndex]['parts'][] = $encoded;
            }

            $nextIdx = $idx + 1;
            if ($nextIdx < count($stack[$topIndex]['entries'])) {
                $stack[$topIndex]['index'] = $nextIdx;
                $current = $stack[$topIndex]['entries'][$nextIdx]['value'];
                $descending = true;
                continue;
            }

            $frame = array_pop($stack);
            $encoded = $frame['kind'] === 'object'
                ? '{' . implode(',', $frame['parts']) . '}'
                : '[' . implode(',', $frame['parts']) . ']';
        }
    }

    private function encodeScalar(null|bool|string|int $value): string
    {
        return json_encode(
            $value,
            JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_LINE_TERMINATORS | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR,
        );
    }

    /**
     * @param array<array-key, mixed> $object
     * @return array<string, mixed>
     */
    private function sortObjectMembers(array $object): array
    {
        $members = [];
        foreach ($object as $key => $value) {
            $members[(string) $key] = $value;
        }

        uksort($members, static function (string $left, string $right): int {
            return strcmp(
                mb_convert_encoding($left, 'UTF-16BE', 'UTF-8'),
                mb_convert_encoding($right, 'UTF-16BE', 'UTF-8'),
            );
        });

        return $members;
    }

    private function formatNumber(float $number): string
    {
        if (!is_finite($number)) {
            throw new CanonicalizationException('NaN and infinity are not JSON values.');
        }
        if ($number === 0.0) {
            return '0';
        }

        $encoded = json_encode($number, JSON_PRESERVE_ZERO_FRACTION | JSON_THROW_ON_ERROR);
        if (!str_contains($encoded, 'e')) {
            return str_ends_with($encoded, '.0') ? substr($encoded, 0, -2) : $encoded;
        }

        if (preg_match('/^(-?)(\d+)(?:\.(\d+))?e([+-]?\d+)$/', $encoded, $match) !== 1) {
            throw new CanonicalizationException('The number cannot be represented in JCS form.');
        }

        $sign = $match[1];
        $digits = $match[2] . $match[3];
        $digits = rtrim($digits, '0');
        $digits = $digits === '' ? '0' : $digits;
        $exponent = (int) $match[4];

        // ECMAScript uses decimal notation in this inclusive exponent range.
        if ($exponent >= -6 && $exponent < 21) {
            $decimalPosition = strlen($match[2]) + $exponent;
            if ($decimalPosition <= 0) {
                return $sign . '0.' . str_repeat('0', -$decimalPosition) . $digits;
            }
            if ($decimalPosition >= strlen($digits)) {
                return $sign . $digits . str_repeat('0', $decimalPosition - strlen($digits));
            }

            return $sign . substr($digits, 0, $decimalPosition) . '.' . substr($digits, $decimalPosition);
        }

        $mantissa = $match[2];
        $fraction = rtrim($match[3], '0');
        if ($fraction !== '') {
            $mantissa .= '.' . $fraction;
        }

        return $sign . $mantissa . 'e' . ($exponent >= 0 ? '+' : '') . $exponent;
    }
}

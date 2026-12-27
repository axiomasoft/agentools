<?php

declare(strict_types=1);

namespace AgenTools\Schema;

/**
 * Iterative JSON validator used solely to reject duplicate object member names
 * and enforce container depth without consuming PHP call-stack frames.
 */
final class JsonObjectNameValidator
{
    private const int FRAME_OBJECT = 1;
    private const int FRAME_ARRAY = 2;

    private int $offset = 0;

    private int $length;

    public function __construct(private readonly string $json)
    {
        $this->length = strlen($json);
    }

    public function assertValid(): void
    {
        /** @var list<array{kind: int, names: array<string, true>}> $stack */
        $stack = [];
        $expectingValue = true;

        while (true) {
            $this->skipWhitespace();
            $token = $this->json[$this->offset] ?? '';

            if ($expectingValue) {
                if ($token === '{') {
                    if (count($stack) >= Canonicalizer::MAX_DEPTH) {
                        throw new CanonicalizationException('Maximum JSON container depth exceeded.');
                    }
                    ++$this->offset;
                    $this->skipWhitespace();
                    if (($this->json[$this->offset] ?? '') === '}') {
                        ++$this->offset;
                        $expectingValue = false;
                        continue;
                    }
                    $frame = ['kind' => self::FRAME_OBJECT, 'names' => []];
                    $this->consumeObjectMember($frame['names']);
                    $stack[] = $frame;
                    $expectingValue = true;
                    continue;
                }

                if ($token === '[') {
                    if (count($stack) >= Canonicalizer::MAX_DEPTH) {
                        throw new CanonicalizationException('Maximum JSON container depth exceeded.');
                    }
                    ++$this->offset;
                    $this->skipWhitespace();
                    if (($this->json[$this->offset] ?? '') === ']') {
                        ++$this->offset;
                        $expectingValue = false;
                        continue;
                    }
                    $stack[] = ['kind' => self::FRAME_ARRAY, 'names' => []];
                    $expectingValue = true;
                    continue;
                }

                match ($token) {
                    '"' => $this->parseString(),
                    't' => $this->consumeLiteral('true'),
                    'f' => $this->consumeLiteral('false'),
                    'n' => $this->consumeLiteral('null'),
                    '-', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' => $this->parseNumber(),
                    default => throw new CanonicalizationException('The JSON text is invalid.'),
                };
                $expectingValue = false;
                continue;
            }

            if ($stack === []) {
                if ($this->offset !== $this->length) {
                    throw new CanonicalizationException('The JSON text is invalid.');
                }
                return;
            }

            $topIndex = array_key_last($stack);
            $top = $stack[$topIndex];
            if ($top['kind'] === self::FRAME_OBJECT) {
                if ($token === '}') {
                    ++$this->offset;
                    array_pop($stack);
                    continue;
                }
                if ($token !== ',') {
                    throw new CanonicalizationException('The JSON text is invalid.');
                }
                ++$this->offset;
                $this->skipWhitespace();
                $names = $top['names'];
                $this->consumeObjectMember($names);
                $stack[$topIndex] = ['kind' => self::FRAME_OBJECT, 'names' => $names];
                $expectingValue = true;
                continue;
            }

            if ($token === ']') {
                ++$this->offset;
                array_pop($stack);
                continue;
            }
            if ($token !== ',') {
                throw new CanonicalizationException('The JSON text is invalid.');
            }
            ++$this->offset;
            $expectingValue = true;
        }
    }

    /** @param array<string, true> $names */
    private function consumeObjectMember(array &$names): void
    {
        $rawName = $this->parseString();
        try {
            $name = json_decode($rawName, true, 512, JSON_THROW_ON_ERROR);
        } catch (\JsonException $exception) {
            throw new CanonicalizationException('The JSON text is invalid.', previous: $exception);
        }
        if (!is_string($name) || array_key_exists($name, $names)) {
            throw new CanonicalizationException('JSON objects with duplicate member names are not canonicalizable.');
        }
        $names[$name] = true;
        $this->skipWhitespace();
        if (($this->json[$this->offset] ?? '') !== ':') {
            throw new CanonicalizationException('The JSON text is invalid.');
        }
        ++$this->offset;
    }

    private function parseString(): string
    {
        $start = $this->offset;
        if (($this->json[$this->offset] ?? '') !== '"') {
            throw new CanonicalizationException('The JSON text is invalid.');
        }
        ++$this->offset;
        while ($this->offset < $this->length) {
            $byte = ord($this->json[$this->offset]);
            if ($byte === 0x22) {
                ++$this->offset;
                return substr($this->json, $start, $this->offset - $start);
            }
            if ($byte === 0x5c) {
                ++$this->offset;
                if ($this->offset >= $this->length) {
                    throw new CanonicalizationException('The JSON text is invalid.');
                }
                $escape = $this->json[$this->offset];
                if ($escape === 'u') {
                    ++$this->offset;
                    if ($this->offset + 4 > $this->length || !ctype_xdigit(substr($this->json, $this->offset, 4))) {
                        throw new CanonicalizationException('The JSON text is invalid.');
                    }
                    $this->offset += 4;
                    continue;
                }
                if (!str_contains('"\\/bfnrt', $escape)) {
                    throw new CanonicalizationException('The JSON text is invalid.');
                }
                ++$this->offset;
                continue;
            }
            if ($byte < 0x20) {
                throw new CanonicalizationException('The JSON text is invalid.');
            }
            ++$this->offset;
        }

        throw new CanonicalizationException('The JSON text is invalid.');
    }

    private function consumeLiteral(string $literal): void
    {
        if (substr($this->json, $this->offset, strlen($literal)) !== $literal) {
            throw new CanonicalizationException('The JSON text is invalid.');
        }
        $this->offset += strlen($literal);
    }

    private function parseNumber(): void
    {
        if (preg_match('/\G-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/A', $this->json, $match, 0, $this->offset) !== 1) {
            throw new CanonicalizationException('The JSON text is invalid.');
        }
        $this->offset += strlen($match[0]);
    }

    private function skipWhitespace(): void
    {
        while ($this->offset < $this->length && str_contains(" \n\r\t", $this->json[$this->offset])) {
            ++$this->offset;
        }
    }
}

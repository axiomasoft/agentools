<?php

declare(strict_types=1);

namespace AgenTools\Schema;

/** Lightweight JSON parser used solely to reject duplicate object member names. */
final class JsonObjectNameValidator
{
    private int $offset = 0;

    private int $length;

    public function __construct(private readonly string $json)
    {
        $this->length = strlen($json);
    }

    public function assertValid(): void
    {
        $this->skipWhitespace();
        $this->parseValue(0);
        $this->skipWhitespace();
        if ($this->offset !== $this->length) {
            throw new CanonicalizationException('The JSON text is invalid.');
        }
    }

    private function parseValue(int $depth): void
    {
        $this->skipWhitespace();
        $token = $this->json[$this->offset] ?? '';
        if ($depth >= Canonicalizer::MAX_DEPTH && ($token === '{' || $token === '[')) {
            throw new CanonicalizationException('Maximum JSON container depth exceeded.');
        }
        match ($token) {
            '{' => $this->parseObject($depth + 1),
            '[' => $this->parseArray($depth + 1),
            '"' => $this->parseString(),
            't' => $this->consumeLiteral('true'),
            'f' => $this->consumeLiteral('false'),
            'n' => $this->consumeLiteral('null'),
            '-', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' => $this->parseNumber(),
            default => throw new CanonicalizationException('The JSON text is invalid.'),
        };
    }

    private function parseObject(int $depth): void
    {
        ++$this->offset;
        $this->skipWhitespace();
        if (($this->json[$this->offset] ?? '') === '}') {
            ++$this->offset;
            return;
        }

        $names = [];
        while (true) {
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
            $this->parseValue($depth);
            $this->skipWhitespace();
            $token = $this->json[$this->offset] ?? '';
            if ($token === '}') {
                ++$this->offset;
                return;
            }
            if ($token !== ',') {
                throw new CanonicalizationException('The JSON text is invalid.');
            }
            ++$this->offset;
            $this->skipWhitespace();
        }
    }

    private function parseArray(int $depth): void
    {
        ++$this->offset;
        $this->skipWhitespace();
        if (($this->json[$this->offset] ?? '') === ']') {
            ++$this->offset;
            return;
        }

        while (true) {
            $this->parseValue($depth);
            $this->skipWhitespace();
            $token = $this->json[$this->offset] ?? '';
            if ($token === ']') {
                ++$this->offset;
                return;
            }
            if ($token !== ',') {
                throw new CanonicalizationException('The JSON text is invalid.');
            }
            ++$this->offset;
        }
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
                $escape = $this->json[$this->offset] ?? '';
                if ($escape === 'u') {
                    $this->offset += 5;
                    continue;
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

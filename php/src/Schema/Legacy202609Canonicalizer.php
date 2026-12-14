<?php

declare(strict_types=1);

namespace AgenTools\Schema;

/** Read-only profile. The two separators occur literally only inside JSON strings. */
final class Legacy202609Canonicalizer
{
    public function canonicalize(mixed $value): string
    {
        return str_replace(
            ["\u{2028}", "\u{2029}"],
            ['\\u2028', '\\u2029'],
            (new Canonicalizer())->canonicalize($value),
        );
    }
}

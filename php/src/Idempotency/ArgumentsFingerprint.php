<?php

declare(strict_types=1);

namespace AgenTools\Idempotency;

use AgenTools\Schema\Canonicalizer;
use AgenTools\Schema\PayloadLimit;

/** SHA-256 fingerprint of JCS canonicalized domain arguments. */
final readonly class ArgumentsFingerprint
{
    public function __construct(public string $value)
    {
        if (preg_match('/^sha-256:[0-9a-f]{64}$/D', $value) !== 1) {
            throw new \InvalidArgumentException('Argument fingerprint must be a sha-256 digest.');
        }
    }

    public static function fromJcs(string $canonicalArguments): self
    {
        return new self('sha-256:' . hash('sha256', $canonicalArguments));
    }

    /** The only SDK path from domain arguments to their idempotency fingerprint. */
    public static function fromArguments(mixed $arguments, Canonicalizer $canonicalizer): self
    {
        $full = $arguments === [] ? (object) [] : $arguments;
        $canonical = $canonicalizer->canonicalize($full);
        PayloadLimit::Arguments->assertFits($canonical);
        $members = $full instanceof \stdClass ? get_object_vars($full) : $full;
        if (is_array($members) && (array_key_exists('_meta', $members) || array_key_exists('confirmation_token', $members))) {
            $canonical = $canonicalizer->canonicalize(self::domainArguments($arguments));
        }
        return self::fromJcs($canonical);
    }

    /**
     * IDE-6, IDE-7: the confirmation token is an ordinary commit argument, and
     * _meta is not a domain argument. Both phases must ignore them or the
     * prepare and commit fingerprints can never match.
     */
    private static function domainArguments(mixed $arguments): mixed
    {
        if (is_array($arguments) && ($arguments === [] || !array_is_list($arguments))) {
            unset($arguments['confirmation_token'], $arguments['_meta']);

            return (object) $arguments;
        }
        if ($arguments instanceof \stdClass) {
            $copy = clone $arguments;
            unset($copy->confirmation_token, $copy->_meta);

            return $copy;
        }

        return $arguments;
    }
}

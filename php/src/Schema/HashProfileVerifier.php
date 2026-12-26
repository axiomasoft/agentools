<?php

declare(strict_types=1);

namespace AgenTools\Schema;

use DomainException;
use InvalidArgumentException;
use stdClass;

final class HashProfileVerifier
{
    public const string HASH_DOMAIN_V1 = 'agentools/hash;alg=sha256;canon=rfc8785-v1';

    /** @var array<string, CanonProfile> */
    private array $pins = [];

    /**
     * The store may supply an atomic insert-or-read of the winning profile
     * for recordRef. Without a store, pins live for this verifier's lifetime.
     *
     * @param null|\Closure(string, CanonProfile): CanonProfile $pin
     */
    public function __construct(private readonly ?\Closure $pin = null) {}

    public function canonicalizeJson(string $json): string
    {
        // Check integer tokens before PHP can turn a long literal into a double.
        $tokens = '~"(?:[^"\\\\]++|\\\\.)*+"(*SKIP)(*F)|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?~';
        if (preg_match_all($tokens, $json, $matches) === false) {
            throw new InvalidArgumentException('invalid_json');
        }
        foreach ($matches[0] as $token) {
            if (strpbrk($token, '.eE') === false && abs((int) $token) > 9007199254740991) {
                throw new InvalidArgumentException('unsafe_integer_range');
            }
        }
        try {
            return (new Canonicalizer())->canonicalizeJson($json);
        } catch (CanonicalizationException $e) {
            $code = match (true) {
                str_contains($e->getMessage(), 'duplicate') => 'duplicate_object_key',
                $e->getPrevious()?->getCode() === JSON_ERROR_UTF16 => 'invalid_unicode_surrogate',
                $e->getPrevious()?->getCode() === JSON_ERROR_DEPTH,
                str_contains($e->getMessage(), 'depth') => 'maximum_depth_exceeded',
                default => 'invalid_json',
            };
            throw new InvalidArgumentException($code, previous: $e);
        }
    }

    private function validate(mixed $value, int $depth = 0): void
    {
        if (is_int($value) && abs($value) > 9007199254740991) {
            throw new InvalidArgumentException('unsafe_integer_range');
        }
        if (is_array($value) || $value instanceof stdClass) {
            if ($depth >= Canonicalizer::MAX_DEPTH) {
                throw new InvalidArgumentException('maximum_depth_exceeded');
            }
            foreach ($value instanceof stdClass ? get_object_vars($value) : $value as $item) {
                $this->validate($item, $depth + 1);
            }
        }
    }

    public function detectPhpAssocCollapseRisk(mixed $value): bool
    {
        /** @var list<array{value: mixed, depth: int}> $stack */
        $stack = [['value' => $value, 'depth' => 0]];
        while ($stack !== []) {
            $item = array_pop($stack);
            $node = $item['value'];
            $depth = $item['depth'];
            if ($node instanceof stdClass) {
                $vars = get_object_vars($node);
                ksort($vars);
                if (array_is_list($vars)) {
                    return true;
                }
                if ($depth >= Canonicalizer::MAX_DEPTH) {
                    throw new InvalidArgumentException('maximum_depth_exceeded');
                }
                foreach ($vars as $child) {
                    $stack[] = ['value' => $child, 'depth' => $depth + 1];
                }
                continue;
            }
            if (is_array($node)) {
                if ($node === []) {
                    return true;
                }
                if ($depth >= Canonicalizer::MAX_DEPTH) {
                    throw new InvalidArgumentException('maximum_depth_exceeded');
                }
                foreach ($node as $child) {
                    $stack[] = ['value' => $child, 'depth' => $depth + 1];
                }
            }
        }
        return false;
    }

    private function digest(string $tenantId, string $domain, mixed $payload, CanonProfile $profile): string
    {
        if (preg_match('/^[a-z][a-z0-9._-]{0,63}$/D', $domain) !== 1) {
            throw new InvalidArgumentException('invalid_domain');
        }
        $this->validate($payload, 1);
        $envelope = ['tenant_id' => $tenantId, 'domain' => $domain, 'payload' => $payload];
        $bytes = match ($profile) {
            CanonProfile::Rfc8785V1 => (new Canonicalizer())->canonicalize(['hash_domain' => self::HASH_DOMAIN_V1] + $envelope),
            CanonProfile::Legacy202609Escaped => (new Legacy202609Canonicalizer())->canonicalize(['revision' => 'platform/v1'] + $envelope),
            default => throw new DomainException('HASH_MISMATCH'),
        };
        return 'sha-256:' . hash('sha256', $bytes);
    }

    public function hashV1(string $tenantId, string $domain, mixed $payload): string
    {
        return $this->digest($tenantId, $domain, $payload, CanonProfile::Rfc8785V1);
    }

    public function verifyStored(
        string $recordRef,
        CanonProfile $storedProfile,
        string $expectedHash,
        string $tenantId,
        string $domain,
        mixed $payload,
        ?string $rawCanonicalBytes = null,
    ): CanonProfile {
        $untagged = $storedProfile === CanonProfile::Legacy202609Untagged;
        if ($untagged && $rawCanonicalBytes !== null) {
            if (!hash_equals($expectedHash, 'sha-256:' . hash('sha256', $rawCanonicalBytes))) {
                throw new DomainException('HASH_MISMATCH');
            }
            return $this->pin($recordRef, $storedProfile);
        }
        $this->validate($payload);
        if ($untagged && $this->detectPhpAssocCollapseRisk($payload)) {
            throw new DomainException('RECONCILIATION_REQUIRED');
        }
        $profiles = $untagged ? [CanonProfile::Rfc8785V1, CanonProfile::Legacy202609Escaped] : [$storedProfile];
        foreach ($profiles as $profile) {
            if (hash_equals($expectedHash, $this->digest($tenantId, $domain, $payload, $profile))) {
                return $untagged ? $this->pin($recordRef, $profile) : $profile;
            }
        }
        throw new DomainException('HASH_MISMATCH');
    }

    private function pin(string $recordRef, CanonProfile $profile): CanonProfile
    {
        $winner = $this->pins[$recordRef] ??= $this->pin === null ? $profile : ($this->pin)($recordRef, $profile);
        if ($winner !== $profile) {
            throw new DomainException('HASH_MISMATCH');
        }
        return $profile;
    }
}

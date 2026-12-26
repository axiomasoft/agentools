<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Core\Common;

final class CanonicalHasher
{
    private const MAX_DEPTH = 512;

    public function __construct(
        private readonly CanonicalJson $json,
    ) {}

    public function hash(TenantId $tenant, string $domain, mixed $payload): PayloadHash
    {
        if (preg_match('/^[a-z][a-z0-9._-]{0,63}$/D', $domain) !== 1) {
            throw new \InvalidArgumentException('Hash domain is required');
        }
        $this->assertJsonValue($payload);
        return new \AgenToolsPlatform\Core\Common\PayloadHash('sha-256:' . hash('sha256', $this->json->canonicalize([
            'revision' => 'platform/v1', 'tenant_id' => $tenant->value,
            'domain' => $domain, 'payload' => $payload,
        ])));
    }

    private function assertJsonValue(mixed $value): void
    {
        /** @var list<array{value: mixed, depth: int}> $stack */
        $stack = [['value' => $value, 'depth' => 0]];
        $size = 1;
        while ($size > 0) {
            $item = $stack[--$size];
            $node = $item['value'];
            $depth = $item['depth'];
            if (is_int($node) && ($node > 9007199254740991 || $node < -9007199254740991)) {
                throw new \InvalidArgumentException('Integer outside the interoperable JSON range');
            }
            if (is_float($node) && !is_finite($node)) {
                throw new \InvalidArgumentException('Non-finite JSON number');
            }
            if ($node instanceof \stdClass) {
                $node = get_object_vars($node);
            }
            if (is_array($node)) {
                if ($depth >= self::MAX_DEPTH) {
                    throw new \InvalidArgumentException('Maximum JSON container depth exceeded');
                }
                foreach ($node as $child) {
                    $stack[$size++] = ['value' => $child, 'depth' => $depth + 1];
                }
            } elseif ($node !== null && !is_string($node) && !is_int($node) && !is_float($node) && !is_bool($node)) {
                throw new \InvalidArgumentException('Only JSON values can be hashed');
            }
        }
    }
}

<?php

declare(strict_types=1);

namespace AgenTools\Tests\Persistence;

use AgenTools\Persistence\EventStoreSupport;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class EventPayloadGapTest extends TestCase
{
    /** ALC-35; reloading a payload must not change the bytes the hash chain canonicalizes. */
    public function testReloadedPayloadKeepsEmptyObjectCanonicalForm(): void
    {
        $canonicalizer = new Canonicalizer();
        self::assertSame([], (new EventStoreSupport())->decodePayload('{}'));
        $payload = ['meta' => new \stdClass(), 'n' => 1];
        $json = json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
        $decoded = (new EventStoreSupport($canonicalizer))->decodePayload($json);

        self::assertSame($canonicalizer->canonicalize($payload), $canonicalizer->canonicalize($decoded));
    }
}

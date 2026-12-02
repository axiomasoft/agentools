<?php

declare(strict_types=1);

namespace AgenTools\Tests\Idempotency;

use AgenTools\Contracts\IdempotencyStore;
use AgenTools\Contracts\ToolPort;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\DeduplicationState;
use AgenTools\Idempotency\IdempotencyAcquisition;
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\IdempotencyLease;
use AgenTools\Idempotency\IdempotencyRequest;
use AgenTools\Idempotency\StoredResultDigest;
use AgenTools\Idempotency\StoredToolResult;
use AgenTools\Idempotency\StoredToolResultCodec;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class ReplayBodyGapTest extends TestCase
{
    /** IDE-12, IDE-41; a stored error replay must keep members this revision does not interpret. */
    public function testStoredErrorReplayKeepsUnknownMembers(): void
    {
        $canonicalizer = new Canonicalizer();
        $original = [
            'code' => 'fina.validation.period_closed',
            'category' => 'validation',
            'retryable' => false,
            'title' => 'Period is closed',
            'vendor_trace' => 'keep-me',
        ];
        $json = json_encode(['error' => $original], JSON_THROW_ON_ERROR);
        $decoded = StoredToolResultCodec::decode($json, 'sha-256:' . str_repeat('ab', 32));

        self::assertSame(
            $canonicalizer->canonicalize($original),
            $canonicalizer->canonicalize($decoded['result']->error?->toArray()),
        );
    }

    /** IDE-12, IDE-17; JSON round-trip must not turn an empty object into an array. */
    public function testStoredSuccessReplayKeepsEmptyObjects(): void
    {
        $canonicalizer = new Canonicalizer();
        $emptyDigest = StoredResultDigest::fromJcs('{}');
        $empty = StoredToolResultCodec::encode(new StoredToolResult(value: []), $emptyDigest);
        self::assertSame('{"value":{}}', $empty['result_json']);
        self::assertSame([], StoredToolResultCodec::decode($empty['result_json'], $empty['digest'])['result']->value);
        $original = ['meta' => new \stdClass()];
        $digest = StoredResultDigest::fromJcs($canonicalizer->canonicalize($original));
        $encoded = StoredToolResultCodec::encode(new StoredToolResult(value: $original), $digest);
        $decoded = StoredToolResultCodec::decode($encoded['result_json'], $encoded['digest']);

        self::assertSame(
            $canonicalizer->canonicalize($original),
            $canonicalizer->canonicalize($decoded['result']->value),
        );
    }

    /** IDE-17; replay must not hand back a body whose canonical digest is not the stored one. */
    public function testReplayRefusesABodyThatDoesNotMatchTheStoredDigest(): void
    {
        $canonicalizer = new Canonicalizer();
        $stored = new StoredToolResult(value: ['paid' => false]);
        $digest = StoredResultDigest::fromJcs($canonicalizer->canonicalize(['paid' => true]));
        $store = new class ($stored, $digest) implements IdempotencyStore {
            public function __construct(private StoredToolResult $stored, private StoredResultDigest $digest)
            {
            }

            public function acquire(IdempotencyRequest $request, \DateTimeImmutable $now, \DateInterval $leaseDuration): IdempotencyAcquisition
            {
                return new IdempotencyAcquisition(
                    DeduplicationState::DuplicateCompleted,
                    storedResult: $this->stored,
                    storedResultDigest: $this->digest,
                );
            }

            public function heartbeat(IdempotencyLease $lease, \DateTimeImmutable $now, \DateInterval $leaseDuration): IdempotencyLease
            {
                throw new \LogicException('not used');
            }

            public function complete(IdempotencyLease $lease, StoredToolResult $result, StoredResultDigest $digest, \DateTimeImmutable $now): void
            {
                throw new \LogicException('not used');
            }

            public function fail(IdempotencyLease $lease, StoredToolResult $result, StoredResultDigest $digest, \DateTimeImmutable $now): void
            {
                throw new \LogicException('not used');
            }

            public function cleanup(\DateTimeImmutable $now): int
            {
                return 0;
            }
        };
        $port = new class implements ToolPort {
            public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
            {
                return ToolExecutionResult::success(['executed' => true]);
            }
        };
        $coordinator = new IdempotencyCoordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
            $port,
            $canonicalizer,
            'tenant-1',
            'action-1',
        );

        try {
            $result = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
            self::fail('Replay returned ' . json_encode($result->value) . ' for a digest of a different body.');
        } catch (\LogicException $exception) {
            self::assertStringContainsString('digest', $exception->getMessage());
        }
    }
}

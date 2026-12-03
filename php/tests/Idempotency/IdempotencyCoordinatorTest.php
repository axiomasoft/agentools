<?php

declare(strict_types=1);

namespace AgenTools\Tests\Idempotency;

use AgenTools\Contracts\ExternalEffectProbe;
use AgenTools\Contracts\ToolPort;
use AgenTools\Error\ErrorCategory;
use AgenTools\Error\ToolError;
use AgenTools\Error\ToolExecutionException;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\ArgumentsFingerprint;
use AgenTools\Idempotency\DeduplicationPolicy;
use AgenTools\Idempotency\DeduplicationState;
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\IdempotencyKey;
use AgenTools\Idempotency\IdempotencyRequest;
use AgenTools\Idempotency\IdempotencyScope;
use AgenTools\TestKit\InMemoryDeduplicationStore;
use AgenTools\Idempotency\StoredToolResult;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class IdempotencyCoordinatorTest extends TestCase
{
    public function testUnknownHighRiskDeniesBeforeInsert(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $calls = 0;
        $coordinator = $this->coordinator($store, new ToolIdempotencyCatalog([], ['pay' => 'write']), function () use (&$calls): ToolExecutionResult {
            $calls++;
            return ToolExecutionResult::success(['ok' => true]);
        });
        $result = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertTrue($result->isError());
        self::assertSame('agentools.precondition.idempotency_capability_unknown', $result->error?->code);
        self::assertSame(0, $calls);
        $later = $this->coordinator($store, new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']), function () use (&$calls): ToolExecutionResult {
            $calls++;
            return ToolExecutionResult::success(['ok' => true]);
        })->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertFalse($later->isError());
        self::assertSame(1, $calls);
    }

    public function testPayloadRejectionPrecedesAcquisitionAndOversizedOutcomesReplay(): void
    {
        foreach (['success', 'failure'] as $outcome) {
            $calls = 0;
            $coordinator = $this->coordinator(
                new InMemoryDeduplicationStore($this->policy()),
                new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
                function () use (&$calls, $outcome): ToolExecutionResult {
                    ++$calls;
                    $large = str_repeat('é', 524288);
                    if ($outcome === 'failure') {
                        throw new ToolExecutionException(new ToolError('demo.validation.large', 'validation', false, 'large', $large));
                    }
                    return ToolExecutionResult::success(['text' => $large]);
                },
            );
            $denied = $coordinator->call('pay', ['_meta' => str_repeat('é', 131072)], 'at1:abcdefgh');
            self::assertSame('agentools.budget.limit_exceeded', $denied->error?->code);
            self::assertSame(0, $calls);
            $result = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
            $replay = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
            self::assertSame('agentools.budget.limit_exceeded', $result->error?->code);
            self::assertSame($result->error->toArray(), $replay->error?->toArray());
            self::assertSame(1, $calls);
        }
    }

    public function testNativeKeyForwardsTheDurableKey(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $seen = [];
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
            function (string $tool, array $arguments, string $key) use (&$seen): ToolExecutionResult {
                $seen[] = $key;
                return ToolExecutionResult::success(['ok' => true]);
            },
        );
        $first = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertFalse($first->isError());
        self::assertSame(['at1:abcdefgh'], $seen);
    }

    public function testAtMostOnceTakeoverStoresAmbiguousWithoutInvoke(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $now = new \DateTimeImmutable('2026-09-20T10:00:00+00:00');
        $clock = static function () use (&$now): \DateTimeImmutable {
            return $now;
        };
        $this->plantInFlight($store, $now);
        $calls = 0;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::AtMostOnceOnly], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                return ToolExecutionResult::success(['ok' => true]);
            },
            $clock,
        );
        $now = $now->add(new \DateInterval('PT31S'));
        $second = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertTrue($second->isError());
        self::assertSame('agentools.precondition.idempotency_ambiguous_effect', $second->error?->code);
        self::assertSame(0, $calls);
        $replay = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertTrue($replay->isError());
        self::assertSame('agentools.precondition.idempotency_ambiguous_effect', $replay->error?->code);
        self::assertSame(0, $calls);
    }

    public function testReadBeforeWriteMissingProbeIsAmbiguousOnTakeover(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $now = new \DateTimeImmutable('2026-09-20T10:00:00+00:00');
        $clock = static function () use (&$now): \DateTimeImmutable {
            return $now;
        };
        $this->plantInFlight($store, $now);
        $calls = 0;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::ReadBeforeWrite], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                return ToolExecutionResult::success(['ok' => true]);
            },
            $clock,
        );
        $now = $now->add(new \DateInterval('PT31S'));
        $second = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertTrue($second->isError());
        self::assertSame('agentools.precondition.idempotency_ambiguous_effect', $second->error?->code);
        self::assertSame(0, $calls);
    }

    public function testReadBeforeWriteProbeReplaysStoredResult(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $now = new \DateTimeImmutable('2026-09-20T10:00:00+00:00');
        $clock = static function () use (&$now): \DateTimeImmutable {
            return $now;
        };
        $this->plantInFlight($store, $now);
        $calls = 0;
        $probe = new class implements ExternalEffectProbe {
            public function find(string $tool, string $idempotencyKey): StoredToolResult
            {
                return new StoredToolResult(value: ['probed' => true]);
            }
        };
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::ReadBeforeWrite], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                return ToolExecutionResult::success(['ok' => true]);
            },
            $clock,
            $probe,
        );
        $now = $now->add(new \DateInterval('PT31S'));
        $second = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertFalse($second->isError());
        self::assertSame(['probed' => true], $second->value);
        self::assertSame(0, $calls);
    }

    public function testTakeoverLeaseIsExtendedFromTheTimeAfterTheProbe(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $now = new \DateTimeImmutable('2026-09-20T10:00:00+00:00');
        $clock = static function () use (&$now): \DateTimeImmutable {
            return $now;
        };
        $this->plantInFlight($store, $now);
        $probe = new class ($now) implements ExternalEffectProbe {
            public function __construct(private \DateTimeImmutable &$now)
            {
            }

            public function find(string $tool, string $idempotencyKey): ?StoredToolResult
            {
                $this->now = $this->now->add(new \DateInterval('PT25S'));
                return null;
            }
        };
        $competitor = null;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::ReadBeforeWrite], ['pay' => 'write']),
            function () use (&$now, &$competitor, $store): ToolExecutionResult {
                // 35s after the takeover, a lease extended from the acquisition time has
                // already expired, while one extended from the current time is still held.
                $now = $now->add(new \DateInterval('PT10S'));
                $competitor = $store->acquire(
                    new IdempotencyRequest(
                        new IdempotencyScope('tenant-1', 'pay', new IdempotencyKey('at1:abcdefgh')),
                        ArgumentsFingerprint::fromArguments(['amount' => 1], new Canonicalizer()),
                        'action-2',
                    ),
                    $now,
                    new \DateInterval('PT30S'),
                );
                return ToolExecutionResult::success(['ok' => true]);
            },
            $clock,
            $probe,
        );
        $now = $now->add(new \DateInterval('PT31S'));
        $result = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertFalse($result->isError());
        self::assertSame(DeduplicationState::ConcurrentInFlight, $competitor?->state);
    }

    public function testNativeKeyTakeoverReinvokesTheTool(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $now = new \DateTimeImmutable('2026-09-20T10:00:00+00:00');
        $clock = static function () use (&$now): \DateTimeImmutable {
            return $now;
        };
        $this->plantInFlight($store, $now);
        $calls = 0;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                return ToolExecutionResult::success(['ok' => true]);
            },
            $clock,
        );
        $now = $now->add(new \DateInterval('PT31S'));
        $second = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        self::assertFalse($second->isError());
        self::assertSame(1, $calls);
    }

    /** IDE-12, IDE-13, IDE-23; a thrown tool-execution error is stored and replayed, not left in flight. */
    public function testThrownToolErrorIsStoredAndReplayed(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $calls = 0;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                throw new ToolExecutionException(new ToolError('acme.validation.amount_too_large', ErrorCategory::VALIDATION, false, 'Amount is too large.'));
            },
        );

        $first = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
        $second = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');

        self::assertSame('acme.validation.amount_too_large', $first->error?->code);
        self::assertSame('acme.validation.amount_too_large', $second->error?->code);
        self::assertSame(1, $calls);
    }

    /** IDE-14, HRD-17, HRD-18; an unknown failure keeps the lease: a retry inside it is in flight, later takeover follows capability. */
    public function testUnexpectedThrowableKeepsTheLease(): void
    {
        $store = new InMemoryDeduplicationStore($this->policy());
        $calls = 0;
        $coordinator = $this->coordinator(
            $store,
            new ToolIdempotencyCatalog(['pay' => ToolIdempotencyCapability::NativeKey], ['pay' => 'write']),
            function () use (&$calls): ToolExecutionResult {
                $calls++;
                throw new \RuntimeException('connection reset');
            },
        );

        try {
            $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');
            self::fail('An unexpected throwable must propagate.');
        } catch (\RuntimeException $exception) {
            self::assertSame('connection reset', $exception->getMessage());
        }
        $retry = $coordinator->call('pay', ['amount' => 1], 'at1:abcdefgh');

        self::assertSame('agentools.conflict.idempotency_in_flight', $retry->error?->code);
        self::assertSame(1, $calls);
    }

    /**
     * @param callable(string, array<string, mixed>, string): ToolExecutionResult $handler
     */
    private function coordinator(
        InMemoryDeduplicationStore $store,
        ToolIdempotencyCatalog $catalog,
        callable $handler,
        ?\Closure $clock = null,
        ?ExternalEffectProbe $probe = null,
    ): IdempotencyCoordinator {
        $port = new class ($handler) implements ToolPort {
            /** @param callable(string, array<string, mixed>, string): ToolExecutionResult $handler */
            public function __construct(private readonly mixed $handler)
            {
            }

            public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
            {
                return ($this->handler)($tool, $arguments, $idempotencyKey);
            }
        };

        return new IdempotencyCoordinator(
            $store,
            $catalog,
            $port,
            new Canonicalizer(),
            'tenant-1',
            'action-1',
            clock: $clock,
            probe: $probe,
        );
    }

    private function plantInFlight(InMemoryDeduplicationStore $store, \DateTimeImmutable $now): void
    {
        $canonicalizer = new Canonicalizer();
        $store->acquire(
            new IdempotencyRequest(
                new IdempotencyScope('tenant-1', 'pay', new IdempotencyKey('at1:abcdefgh')),
                ArgumentsFingerprint::fromArguments(['amount' => 1], $canonicalizer),
                'action-1',
            ),
            $now,
            new \DateInterval('PT30S'),
        );
    }

    private function policy(): DeduplicationPolicy
    {
        return new DeduplicationPolicy(new \DateInterval('P1D'), new \DateInterval('PT0S'), new \DateInterval('PT0S'));
    }
}

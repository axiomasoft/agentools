<?php

declare(strict_types=1);

namespace AgenTools\Tests\Idempotency;

use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\DeduplicationPolicy;
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Reference\Support\InjectableClock;
use AgenTools\Schema\Canonicalizer;
use AgenTools\TestKit\InMemoryDeduplicationStore;
use PHPUnit\Framework\TestCase;

final class LongToolCallTest extends TestCase
{
    /** @return array{InjectableClock, \Fiber<mixed, mixed, mixed, mixed>, IdempotencyCoordinator, LocalReceiptTool} */
    private function workers(): array
    {
        $clock = new InjectableClock();
        $store = new InMemoryDeduplicationStore(new DeduplicationPolicy(new \DateInterval('P1D'), new \DateInterval('PT0S'), new \DateInterval('PT0S')));
        $catalog = new ToolIdempotencyCatalog(['reserve' => ToolIdempotencyCapability::NativeKey]);
        $port = new LocalReceiptTool();
        $make = static fn (string $worker) => new IdempotencyCoordinator(
            $store, $catalog, $port, new Canonicalizer(), 'tenant', $worker, clock: $clock,
        );
        $first = new \Fiber(static fn () => $make('first')->call('reserve', [], 'at1:abcdefgh'));
        $first->start();
        return [$clock, $first, $make('second'), $port];
    }

    public function testHeartbeatPreventsTakeoverDuringLongCall(): void
    {
        [$clock, $first, $second, $port] = $this->workers();
        $clock->advance('PT20S');
        $first->resume();
        $clock->advance('PT20S');
        self::assertSame('agentools.conflict.idempotency_in_flight', $second->call('reserve', [], 'at1:abcdefgh')->error?->code);
        $first->resume();
        $outcome = $first->getReturn();
        self::assertInstanceOf(ToolExecutionResult::class, $outcome);
        self::assertSame(['receipt' => 1], $outcome->value);
        self::assertSame(1, $port->calls);
    }

    public function testTakeoverRecoversEffectAndFencesResumingWorker(): void
    {
        [$clock, $first, $second, $port] = $this->workers();
        $first->resume(); // The downstream receipt is durable. The journal write is pending.
        $clock->advance('PT31S');
        self::assertSame(['receipt' => 1], $second->call('reserve', [], 'at1:abcdefgh')->value);
        $first->resume();
        $outcome = $first->getReturn();
        self::assertInstanceOf(ToolExecutionResult::class, $outcome);
        self::assertSame('agentools.conflict.idempotency_lost_lease', $outcome->error?->code);
        self::assertSame(['receipt' => 1], $second->call('reserve', [], 'at1:abcdefgh')->value);
        self::assertSame(2, $port->calls);
        self::assertSame(['at1:abcdefgh' => 1], $port->receipts);
    }
}

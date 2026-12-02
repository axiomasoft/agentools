<?php

declare(strict_types=1);

namespace AgenTools\Tests\Persistence;

use AgenTools\Action\ActionEvent;
use AgenTools\Action\Actor;
use AgenTools\Action\EventIdCollision;
use AgenTools\Action\JournalHashChain;
use AgenTools\Action\VersionConflict;
use AgenTools\Contracts\EventStore;
use AgenTools\Persistence\AppendResult;
use AgenTools\Persistence\PdoPostgresEventStore;
use AgenTools\Persistence\UncommittedEvent;
use AgenTools\Reference\Persistence\SqliteEventLog;
use AgenTools\Schema\Canonicalizer;
use AgenTools\Tests\Support\PostgresRequirement;
use PHPUnit\Framework\TestCase;

final class PdoPostgresEventStoreTest extends TestCase
{
    private static ?\PDO $pdo = null;

    public static function setUpBeforeClass(): void
    {
        $dsn = getenv('AGENTOOLS_TEST_PG_DSN') ?: 'pgsql:host=127.0.0.1;port=55432;dbname=agentools_test';
        try {
            self::$pdo = new \PDO($dsn, 'agentools', 'agentools-test', [\PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION]);
        } catch (\PDOException) {
            self::$pdo = null;
        }
        if (self::$pdo === null) {
            return;
        }
        $sql = file_get_contents(dirname(__DIR__, 3) . '/fixtures/hardening/sql/event-store.v1.sql');
        self::assertIsString($sql);
        self::$pdo->exec('DROP TABLE IF EXISTS agentools_events');
        self::$pdo->exec('DROP TABLE IF EXISTS agentools_event_streams');
        self::$pdo->exec($sql);
    }

    protected function setUp(): void
    {
        if ($this->name() === 'testSqliteEventLogIsNotTheDurableArbiter') {
            return;
        }
        if (self::$pdo === null) {
            PostgresRequirement::unavailable();
        }
        self::$pdo->exec('TRUNCATE agentools_events, agentools_event_streams RESTART IDENTITY');
    }

    public function testImplementsEventStore(): void
    {
        self::assertInstanceOf(EventStore::class, $this->store());
    }

    public function testSqliteEventLogIsNotTheDurableArbiter(): void
    {
        $path = (new \ReflectionClass(SqliteEventLog::class))->getFileName();
        self::assertNotFalse($path);
        $source = (string) file_get_contents($path);
        self::assertStringContainsString('Insufficient for P5.3 durable close', $source);
        self::assertStringNotContainsString('implements EventStore', $source);
    }

    public function testFiftyAppendsYieldOneWinner(): void
    {
        $store = $this->store();
        $winner = 0;
        $conflicts = 0;
        for ($i = 0; $i < 50; $i++) {
            try {
                $store->append('tenant-a', 'action-1', 0, [$this->event(sprintf('aa%030d', $i))]);
                $winner++;
            } catch (VersionConflict) {
                $conflicts++;
            }
        }
        self::assertSame(1, $winner);
        self::assertSame(49, $conflicts);
        self::assertCount(1, $store->load('tenant-a', 'action-1')->events);
    }

    public function testTwoConnectionsOneWinner(): void
    {
        $storeA = new PdoPostgresEventStore(self::connect());
        $storeB = new PdoPostgresEventStore(self::connect());
        $storeA->append('tenant-a', 'action-1', 0, [$this->event('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')]);
        $this->expectException(VersionConflict::class);
        $storeB->append('tenant-a', 'action-1', 0, [$this->event('cccccccccccccccccccccccccccccccc')]);
    }

    public function testAtomicTwoEventBatchRollback(): void
    {
        $store = $this->store();
        $store->append('tenant-a', 'action-1', 0, [
            $this->event('dddddddddddddddddddddddddddddddd'),
            $this->event('eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee'),
        ]);
        try {
            $store->append('tenant-a', 'action-1', 0, [
                $this->event('ffffffffffffffffffffffffffffffff'),
                $this->event('11111111111111111111111111111111'),
            ]);
            self::fail('expected version conflict');
        } catch (VersionConflict) {
        }
        self::assertCount(2, $store->load('tenant-a', 'action-1')->events);
    }

    public function testIdenticalReplayInsertsZeroRows(): void
    {
        $store = $this->store();
        $batch = [$this->event('22222222222222222222222222222222')];
        $store->append('tenant-a', 'action-1', 0, $batch);
        $replay = $store->append('tenant-a', 'action-1', 0, $batch);
        self::assertSame(AppendResult::IDEMPOTENT_REPLAY, $replay->outcome);
        self::assertCount(1, $store->load('tenant-a', 'action-1')->events);
        $query = $this->storePdo()->query('SELECT COUNT(*) FROM agentools_events');
        self::assertNotFalse($query);
        self::assertSame(1, (int) $query->fetchColumn());
    }

    public function testPayloadCollisionDoesNotOverwrite(): void
    {
        $store = $this->store();
        $id = '33333333333333333333333333333333';
        $store->append('tenant-a', 'action-1', 0, [$this->event($id, payload: ['v' => 1])]);
        try {
            $store->append('tenant-a', 'action-1', 0, [$this->event($id, payload: ['v' => 2])]);
            self::fail('expected collision');
        } catch (EventIdCollision) {
        }
        $page = $store->load('tenant-a', 'action-1');
        self::assertSame(['v' => 1], $page->events[0]->payload);
    }

    public function testPagesAbutWithoutGaps(): void
    {
        $store = $this->store();
        $batch = [];
        for ($i = 0; $i < 5; $i++) {
            $batch[] = $this->event(sprintf('%032d', $i + 40));
        }
        $store->append('tenant-a', 'action-1', 0, $batch);
        $first = $store->load('tenant-a', 'action-1', 0, 2);
        $second = $store->load('tenant-a', 'action-1', $first->lastSeq, 2);
        self::assertSame([1, 2], array_map(static fn ($event) => $event->seq, $first->events));
        self::assertSame([3, 4], array_map(static fn ($event) => $event->seq, $second->events));
        self::assertSame($first->lastSeq + 1, $second->events[0]->seq);
        self::assertGreaterThan(0, $first->events[0]->seq);
    }

    public function testIdentityPositionAssigned(): void
    {
        $store = $this->store();
        $result = $store->append('tenant-a', 'action-1', 0, [$this->event('44444444444444444444444444444444')]);
        self::assertGreaterThan(0, $result->lastGlobalPosition);
        $query = $this->storePdo()->query('SELECT global_position FROM agentools_events LIMIT 1');
        self::assertNotFalse($query);
        self::assertSame($result->lastGlobalPosition, (int) $query->fetchColumn());
    }

    /** Event-store hash chain stays verifiable after reload whatever the input offset, precision or session time zone. */
    public function testHashChainSurvivesReloadOfNonCanonicalTimestamps(): void
    {
        $pdo = $this->storePdo();
        $pdo->exec("SET TIME ZONE 'Asia/Kathmandu'");
        $store = new PdoPostgresEventStore($pdo);
        $store->append('tenant-a', 'action-1', 0, [
            $this->event(sprintf('ab%030d', 1), timestamp: '2026-09-20T10:00:00.25Z'),
            $this->event(sprintf('ab%030d', 2), timestamp: '2026-09-20T12:00:01+02:00'),
        ]);
        $store->append('tenant-a', 'action-1', 2, [
            $this->event(sprintf('ab%030d', 3), timestamp: '2026-09-20T10:00:02.1234567Z'),
        ]);
        $store->append('tenant-a', 'action-1', 3, [
            $this->event(sprintf('ab%030d', 4), timestamp: '2026-09-20T10:00:03Z'),
        ]);

        $events = $store->load('tenant-a', 'action-1')->events;
        $chain = new JournalHashChain(new Canonicalizer());

        self::assertNull($events[0]->previousHash);
        for ($i = 1, $count = count($events); $i < $count; $i++) {
            self::assertSame($chain->hash($events[$i - 1]), $events[$i]->previousHash, 'broken chain at seq ' . $events[$i]->seq);
        }
        self::assertSame(
            ['2026-09-20T10:00:00.25Z', '2026-09-20T12:00:01+02:00', '2026-09-20T10:00:02.1234567Z', '2026-09-20T10:00:03Z'],
            array_map(static fn (ActionEvent $event): string => $event->timestamp, $events),
        );
    }

    public function testIdempotentReplayKeepsTheOriginalContentHashIdentity(): void
    {
        $store = $this->store();
        $event = $this->event(sprintf('ac%030d', 1), timestamp: '2026-09-20T10:00:00.25Z');
        $store->append('tenant-a', 'action-1', 0, [$event]);

        $replay = $store->append('tenant-a', 'action-1', 0, [$event]);

        self::assertSame(AppendResult::IDEMPOTENT_REPLAY, $replay->outcome);
    }

    /** A schema whose name contains a table name must not be rewritten a second time. */
    public function testSchemaNamedLikeATableQualifiesEveryStatement(): void
    {
        $pdo = $this->storePdo();
        $sql = file_get_contents(dirname(__DIR__, 3) . '/fixtures/hardening/sql/event-store.v1.sql');
        self::assertIsString($sql);
        $pdo->exec('DROP SCHEMA IF EXISTS agentools_events CASCADE');
        $pdo->exec('CREATE SCHEMA agentools_events');
        try {
            $pdo->exec('SET search_path TO agentools_events');
            $pdo->exec($sql);
            $pdo->exec('SET search_path TO DEFAULT');
            $store = new PdoPostgresEventStore($pdo, schema: 'agentools_events');
            $store->append('tenant-a', 'action-1', 0, [$this->event(sprintf('ad%030d', 1))]);

            self::assertCount(1, $store->load('tenant-a', 'action-1')->events);
            $count = $pdo->query('SELECT count(*) FROM agentools_events.agentools_events');
            self::assertNotFalse($count);
            self::assertSame(1, (int) $count->fetchColumn());
        } finally {
            $pdo->exec('SET search_path TO DEFAULT');
            $pdo->exec('DROP SCHEMA agentools_events CASCADE');
        }
    }

    private function store(): PdoPostgresEventStore
    {
        return new PdoPostgresEventStore(self::connect());
    }

    private function storePdo(): \PDO
    {
        return self::connect();
    }

    private static function connect(): \PDO
    {
        $dsn = getenv('AGENTOOLS_TEST_PG_DSN') ?: 'pgsql:host=127.0.0.1;port=55432;dbname=agentools_test';

        return new \PDO($dsn, 'agentools', 'agentools-test', [\PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION]);
    }

    /** @param array<string, mixed> $payload */
    private function event(string $eventId, array $payload = [], string $timestamp = '2026-09-20T10:00:00+00:00'): UncommittedEvent
    {
        return new UncommittedEvent(
            eventId: $eventId,
            kind: 'action_created',
            eventVersion: 1,
            specRevision: 'v1',
            actor: new Actor('user', 'u-1'),
            timestamp: $timestamp,
            payload: $payload,
        );
    }
}

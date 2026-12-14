<?php

declare(strict_types=1);

namespace AgenTools\Bot\Tests\Unit;

use AgenTools\Bot\SqliteBotStore;
use DomainException;
use PDOException;
use PHPUnit\Framework\TestCase;

if (!class_exists(SqliteBotStore::class, false)) {
    spl_autoload_register(static function (string $class): void {
        if (str_starts_with($class, 'AgenTools\\Bot\\')) {
            $path = dirname(__DIR__, 2) . '/src/' . str_replace('\\', '/', substr($class, 14)) . '.php';
            if (is_file($path)) {
                require_once $path;
            }
        }
    });
}

final class SqliteBotStoreTest extends TestCase
{
    /** @var list<string> */
    private array $tempDirs = [];

    protected function tearDown(): void
    {
        foreach ($this->tempDirs as $dir) {
            foreach (glob($dir . '/*') ?: [] as $file) {
                @unlink($file);
            }
            @rmdir($dir);
        }
        $this->tempDirs = [];
    }

    public function testEveryConnectionIsDurable(): void
    {
        [$dbPath, $store] = $this->fixture();
        $reopened = SqliteBotStore::open($dbPath);

        foreach ([$store, $reopened] as $conn) {
            self::assertSame(2, (int) $this->scalar($conn, 'PRAGMA synchronous'));
            self::assertSame(1, (int) $this->scalar($conn, 'PRAGMA foreign_keys'));
            self::assertSame(5000, (int) $this->scalar($conn, 'PRAGMA busy_timeout'));
            self::assertSame('wal', strtolower((string) $this->scalar($conn, 'PRAGMA journal_mode')));
        }
    }

    public function testAdmissionReplayConflictAndFrozenHistory(): void
    {
        [, $store] = $this->fixture();

        foreach ([['changed', 'policy'], ['original', 'changed']] as [$body, $policy]) {
            try {
                $store->admitTurnLocal('c', 'trigger', $body, $policy, 'other', 'x');
                self::fail('Expected Conflict on changed body/policy');
            } catch (DomainException $e) {
                self::assertSame('Conflict', $e->getMessage());
            }
        }

        self::assertSame('t', $store->admitTurnLocal('c', 'trigger', 'original', 'policy', 'other', 'x'));
        self::assertSame('rfc8785-v1', $this->scalar($store, 'SELECT canon_profile FROM agt_turns'));
        self::assertSame(1, (int) $this->scalar($store, 'SELECT count(*) FROM agt_turns'));

        $initial = $store->history('t');
        self::assertSame([['seq' => 1, 'role' => 'user', 'body_ref' => 'original']], $initial);

        $this->assertUniqueViolation(
            static fn (): string => $store->admitTurnLocal('c', 'second', 'later', 'policy', 't2', 'd'),
            'agt_turns.delivery_id',
        );

        $store->admitTurnLocal('c', 'second', 'later', 'policy', 't2', 'd2');
        self::assertSame($initial, $store->history('t'));
        self::assertSame(2, $store->history('t2')[1]['seq']);

        $store->write(static function (\PDO $pdo): void {
            $pdo->exec("UPDATE agt_messages SET visibility = 'hidden' WHERE seq = 1");
        });
        self::assertSame([['seq' => 2, 'role' => 'user', 'body_ref' => 'later']], $store->history('t2'));
    }

    public function testDurableFenceBlocksDuplicatesAndStaleWorkers(): void
    {
        [$dbPath, $store] = $this->fixture();
        $first = $store->acquireLease('t', '2026-01-01', '2026-01-02');
        $fenced = $store->fenceAttempt($first, $this->modelAttempt());

        $reopened = SqliteBotStore::open($dbPath);
        self::assertSame('fenced', $this->scalar($reopened, 'SELECT state FROM agt_attempts'));

        $retry = ['id' => 'retry', 'attempt_no' => 2] + $this->modelAttempt();
        $this->assertUniqueViolation(
            static fn (): array => $reopened->fenceAttempt($fenced, $retry),
            'agt_attempts.turn_id, agt_attempts.step',
        );

        try {
            $reopened->fenceAttempt($first, $retry);
            self::fail('Expected StaleVersion');
        } catch (DomainException $e) {
            self::assertSame('StaleVersion', $e->getMessage());
        }

        try {
            $reopened->acquireLease('t', '2026-01-02', '2026-01-03');
            self::fail('Expected LeaseBusy');
        } catch (DomainException $e) {
            self::assertSame('LeaseBusy', $e->getMessage());
        }

        $current = $reopened->acquireLease('t', '2026-01-03', '2026-01-04');
        self::assertSame($fenced['version'], $current['version']);
        self::assertSame($fenced['epoch'] + 1, $current['epoch']);
        self::assertSame('unknown', $this->scalar($reopened, 'SELECT state FROM agt_attempts'));

        try {
            $reopened->settleAttempt($fenced, 'm', 'succeeded');
            self::fail('Expected StaleEpoch on settleAttempt');
        } catch (DomainException $e) {
            self::assertSame('StaleEpoch', $e->getMessage());
        }

        try {
            $reopened->fenceAttempt($fenced, $this->publishAttempt());
            self::fail('Expected StaleEpoch on fenceAttempt');
        } catch (DomainException $e) {
            self::assertSame('StaleEpoch', $e->getMessage());
        }

        $this->assertUniqueViolation(
            static fn (): array => $reopened->fenceAttempt($current, $retry),
            'agt_attempts.turn_id, agt_attempts.step',
        );
    }

    public function testSettlementPublicationAndSingleAssistantPerTurn(): void
    {
        [$dbPath, $store] = $this->fixture();
        $first = $store->acquireLease('t', '2026-01-01', '2026-01-02');
        $fenced = $store->fenceAttempt($first, $this->modelAttempt());

        try {
            $store->publishLocalAtomic($fenced, 'm', 'answer', 'reply');
            self::fail('Expected Conflict publishing non-publish attempt');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }

        try {
            $store->settleAttempt($fenced, 'other', 'succeeded');
            self::fail('Expected Conflict on unknown attempt id');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }

        $settled = $store->settleAttempt($fenced, 'm', 'succeeded', 'result');
        self::assertSame($fenced['version'] + 1, $settled['version']);
        self::assertSame('result', $this->scalar($store, 'SELECT response_ref FROM agt_attempts'));

        $repeatModel = ['id' => 'repeat'] + $this->modelAttempt();
        $this->assertUniqueViolation(
            static fn (): array => $store->fenceAttempt($settled, $repeatModel),
            'agt_attempts.turn_id, agt_attempts.step, agt_attempts.attempt_no',
        );

        try {
            $store->fenceAttempt($settled, ['idem_key' => 'wrong'] + $this->publishAttempt());
            self::fail('Expected Conflict on wrong publish idem_key');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }

        $publishing = $store->fenceAttempt($settled, $this->publishAttempt());
        $duplicatePublish = ['id' => 'p2', 'step' => 3] + $this->publishAttempt();
        $this->assertUniqueViolation(
            static fn (): array => $store->fenceAttempt($publishing, $duplicatePublish),
            'agt_attempts.idem_key',
        );

        try {
            $store->settleAttempt($publishing, 'p', 'succeeded');
            self::fail('Expected Conflict settling publish with succeeded outside publishLocalAtomic');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }

        $existingMsgId = (string) $this->scalar($store, 'SELECT id FROM agt_messages');
        try {
            $store->publishLocalAtomic($publishing, 'p', $existingMsgId, 'reply');
            self::fail('Expected PDOException on duplicate message id');
        } catch (PDOException) {
        }
        self::assertSame('fenced', $this->scalar($store, "SELECT state FROM agt_attempts WHERE id = 'p'"));
        self::assertSame('publishing', $this->scalar($store, 'SELECT state FROM agt_turns'));

        $store->publishLocalAtomic($publishing, 'p', 'answer', 'reply');
        $reopened = SqliteBotStore::open($dbPath);
        self::assertSame('succeeded', $this->scalar($reopened, "SELECT state FROM agt_attempts WHERE id = 'p'"));
        self::assertSame('completed', $this->scalar($reopened, "SELECT state FROM agt_turns WHERE published_ref = 'answer'"));
        self::assertSame('reply', $this->scalar($reopened, "SELECT body_ref FROM agt_messages WHERE role = 'assistant' AND seq = 2"));

        $this->assertUniqueViolation(
            static fn () => $reopened->write(static function (\PDO $pdo): void {
                $pdo->exec(
                    "INSERT INTO agt_messages (id, conversation_id, seq, role, body_ref, turn_id, created_at)
                     VALUES ('another', 'c', 3, 'assistant', 'reply', 't', CURRENT_TIMESTAMP)"
                );
            }),
            'agt_messages.turn_id',
        );
    }

    public function testUniqueIndexesHashPinAndUncertainPublish(): void
    {
        [$dbPath, $store] = $this->fixture();
        $store->createConversation('other', 'tenant', 'bot', 1, 'v1');
        $store->admitTurnLocal('c', 'second', 'later', 'policy', 't2', 'd2');

        $store->write(static function (\PDO $pdo): void {
            $pdo->exec("UPDATE agt_conversations SET external_ref = 'ref' WHERE id = 'c'");
            $pdo->exec("UPDATE agt_turns SET state = 'running' WHERE id = 't'");
        });

        $cases = [
            ["UPDATE agt_conversations SET external_ref = 'ref' WHERE id = 'other'", 'agt_conversations.tenant_id, agt_conversations.bot_id, agt_conversations.external_ref'],
            ['UPDATE agt_messages SET seq = 1 WHERE seq = 2', 'agt_messages.conversation_id, agt_messages.seq'],
            ["UPDATE agt_messages SET source_key = 'trigger' WHERE seq = 2", 'agt_messages.conversation_id, agt_messages.source_key'],
            ["UPDATE agt_turns SET trigger_key = 'trigger' WHERE id = 't2'", 'agt_turns.bot_id, agt_turns.conversation_key, agt_turns.trigger_key'],
            ["UPDATE agt_turns SET state = 'publishing' WHERE id = 't2'", 'agt_turns.bot_id, agt_turns.conversation_key'],
        ];
        foreach ($cases as [$sql, $columns]) {
            $this->assertUniqueViolation(
                static fn () => $store->write(static function (\PDO $pdo) use ($sql): void {
                    $pdo->exec($sql);
                }),
                $columns,
            );
        }

        // Verify BEGIN IMMEDIATE contention fails fast after busy timeout when another connection holds write lock.
        $competitor = SqliteBotStore::open($dbPath);
        $competitor->pdo()->exec('PRAGMA busy_timeout = 10');
        $store->pdo()->exec('BEGIN IMMEDIATE');
        try {
            $competitor->pdo()->exec('BEGIN IMMEDIATE');
            self::fail('Expected SQLITE_BUSY under BEGIN IMMEDIATE contention');
        } catch (PDOException $e) {
            self::assertSame(5, $e->errorInfo[1] ?? null);
        } finally {
            $store->pdo()->exec('ROLLBACK');
        }

        $store->pinHashVerification('record', 'legacy-2026-09-escaped');
        $store->pinHashVerification('record', 'legacy-2026-09-escaped');
        try {
            $store->pinHashVerification('record', 'rfc8785-v1');
            self::fail('Expected Conflict changing pinned hash profile');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }

        [, $uncertainStore] = $this->fixture();
        $turn = $uncertainStore->acquireLease('t', '2026-01-01', '2026-01-02');
        $publishing = $uncertainStore->fenceAttempt($turn, $this->publishAttempt());
        $uncertain = $uncertainStore->settleAttempt($publishing, 'p', 'unknown', null, 'uncertain_after_send');
        try {
            $uncertainStore->publishLocalAtomic($uncertain, 'p', 'answer', 'reply');
            self::fail('Expected Conflict publishing unknown attempt');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }
        self::assertSame(0, (int) $this->scalar($uncertainStore, "SELECT count(*) FROM agt_messages WHERE role = 'assistant'"));
    }

    public function testFailedSchemaMigrationRollsBackAtomically(): void
    {
        $dir = sys_get_temp_dir() . '/agt_mig_' . bin2hex(random_bytes(8));
        mkdir($dir, 0777, true);
        $this->tempDirs[] = $dir;
        $path = $dir . '/broken.sqlite';

        $raw = new \PDO('sqlite:' . $path, null, null, [
            \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
        ]);
        $raw->exec('CREATE TABLE agt_attempts (id TEXT PRIMARY KEY) STRICT');
        unset($raw);

        try {
            SqliteBotStore::open($path);
            self::fail('Expected PDOException on incompatible pre-existing agt_attempts');
        } catch (PDOException $e) {
            self::assertStringContainsString('turn_id', $e->getMessage());
        }

        $verify = new \PDO('sqlite:' . $path, null, null, [
            \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
        ]);
        $stmt = $verify->query("SELECT name FROM sqlite_master WHERE type IN ('table', 'index') ORDER BY name");
        self::assertNotFalse($stmt);
        $objects = $stmt->fetchAll(\PDO::FETCH_COLUMN);
        self::assertSame(['agt_attempts', 'sqlite_autoindex_agt_attempts_1'], $objects);
    }

    public function testUnknownAttemptSettlementSuspendsTurnWithCasAndUnblocksConversation(): void
    {
        [$dbPath, $store] = $this->fixture();
        $turn1 = $store->acquireLease('t', '2026-01-01', '2026-01-02');
        $fenced1 = $store->fenceAttempt($turn1, $this->modelAttempt());

        // Stale version and stale epoch must both be rejected without altering attempt or turn.
        try {
            $store->settleAttempt($turn1, 'm', 'unknown', null, 'stream_interrupted');
            self::fail('Expected StaleVersion');
        } catch (DomainException $e) {
            self::assertSame('StaleVersion', $e->getMessage());
        }

        $stolen = ['epoch' => $fenced1['epoch'] - 1] + $fenced1;
        try {
            $store->settleAttempt($stolen, 'm', 'unknown', null, 'stream_interrupted');
            self::fail('Expected StaleEpoch');
        } catch (DomainException $e) {
            self::assertSame('StaleEpoch', $e->getMessage());
        }
        self::assertSame('running', $this->scalar($store, "SELECT state FROM agt_turns WHERE id = 't'"));
        self::assertSame('fenced', $this->scalar($store, "SELECT state FROM agt_attempts WHERE id = 'm'"));

        $suspended = $store->settleAttempt($fenced1, 'm', 'unknown', null, 'stream_interrupted');
        self::assertSame($fenced1['version'] + 1, $suspended['version']);
        self::assertSame('suspended_reconciliation', $this->scalar($store, "SELECT state FROM agt_turns WHERE id = 't'"));
        self::assertSame('unknown', $this->scalar($store, "SELECT state FROM agt_attempts WHERE id = 'm'"));

        // Even after lease expiry, re-acquiring a suspended turn is blocked and retains the unknown fence.
        $reopened = SqliteBotStore::open($dbPath);
        try {
            $reopened->acquireLease('t', '2026-01-03', '2026-01-04');
            self::fail('Expected suspended_reconciliation rejection on acquireLease');
        } catch (DomainException $e) {
            self::assertSame('suspended_reconciliation', $e->getMessage());
        }
        self::assertSame($fenced1['epoch'], (int) $this->scalar($reopened, "SELECT epoch FROM agt_turns WHERE id = 't'"));

        // Subsequent trigger in the same conversation executes to completion without serial-index conflict.
        $reopened->admitTurnLocal('c', 'second', 'later', 'policy', 't2', 'd2');
        $turn2 = $reopened->acquireLease('t2', '2026-01-03', '2026-01-04');
        $fencedModel2 = $reopened->fenceAttempt($turn2, ['id' => 'm2'] + $this->modelAttempt());
        $settledModel2 = $reopened->settleAttempt($fencedModel2, 'm2', 'succeeded', 'ok');
        $publishing2 = $reopened->fenceAttempt($settledModel2, ['id' => 'p2', 'idem_key' => 'd2'] + $this->publishAttempt());
        $reopened->publishLocalAtomic($publishing2, 'p2', 'answer2', 'reply2');

        self::assertSame('completed', $this->scalar($reopened, "SELECT state FROM agt_turns WHERE id = 't2'"));
        self::assertSame('suspended_reconciliation', $this->scalar($reopened, "SELECT state FROM agt_turns WHERE id = 't'"));
    }

    public function testMarkTurnFailedRespectsCasAndPreservesCompletedPublication(): void
    {
        [, $store] = $this->fixture();
        $turn = $store->acquireLease('t', '2026-01-01', '2026-01-02');
        $fencedModel = $store->fenceAttempt($turn, $this->modelAttempt());
        $settledModel = $store->settleAttempt($fencedModel, 'm', 'succeeded', 'ok');
        $publishing = $store->fenceAttempt($settledModel, $this->publishAttempt());
        $publishedBody = json_encode(['parts' => [['text' => 'published answer']]], JSON_THROW_ON_ERROR);
        $completed = $store->publishLocalAtomic($publishing, 'p', 'answer1', $publishedBody);

        self::assertSame(['parts' => [['text' => 'published answer']]], $store->inspect('c', 'trigger'));

        // Completed publication must remain immutable and readable after an attempted failure transition.
        try {
            $store->markTurnFailed($completed);
            self::fail('Expected Conflict when marking a completed turn failed');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }
        self::assertSame('completed', $this->scalar($store, "SELECT state FROM agt_turns WHERE id = 't'"));
        self::assertSame(['parts' => [['text' => 'published answer']]], $store->inspect('c', 'trigger'));

        // Guarded CAS rejects stale version and stale epoch on a running turn, then transitions cleanly.
        $store->admitTurnLocal('c', 'trigger2', 'second', 'policy', 't2', 'd2');
        $running = $store->acquireLease('t2', '2026-01-03', '2026-01-04');
        $fenced2 = $store->fenceAttempt($running, ['id' => 'm2'] + $this->modelAttempt());

        try {
            $store->markTurnFailed($running);
            self::fail('Expected StaleVersion');
        } catch (DomainException $e) {
            self::assertSame('StaleVersion', $e->getMessage());
        }

        $staleEpoch = ['epoch' => $fenced2['epoch'] - 1] + $fenced2;
        try {
            $store->markTurnFailed($staleEpoch);
            self::fail('Expected StaleEpoch');
        } catch (DomainException $e) {
            self::assertSame('StaleEpoch', $e->getMessage());
        }
        self::assertSame('running', $this->scalar($store, "SELECT state FROM agt_turns WHERE id = 't2'"));

        $failed = $store->markTurnFailed($fenced2);
        self::assertSame($fenced2['version'] + 1, $failed['version']);
        self::assertSame('failed', $this->scalar($store, "SELECT state FROM agt_turns WHERE id = 't2'"));

        try {
            $store->markTurnFailed($failed);
            self::fail('Expected Conflict when marking an already failed turn failed');
        } catch (DomainException $e) {
            self::assertSame('Conflict', $e->getMessage());
        }
    }

    /**
     * @return array{0: string, 1: SqliteBotStore}
     */
    private function fixture(): array
    {
        $dir = sys_get_temp_dir() . '/agt_store_' . bin2hex(random_bytes(8));
        mkdir($dir, 0777, true);
        $this->tempDirs[] = $dir;
        $path = $dir . '/bot.sqlite';
        $store = SqliteBotStore::open($path);
        $store->createConversation('c', 'tenant', 'bot', 1, 'v1');
        $store->admitTurnLocal('c', 'trigger', 'original', 'policy', 't', 'd');

        return [$path, $store];
    }

    /**
     * @return array{id: string, step: int, attempt_no: int, kind: 'model', idem_class: 'read_only', idem_key: string, request_hash: string}
     */
    private function modelAttempt(): array
    {
        return [
            'id' => 'm',
            'step' => 1,
            'attempt_no' => 1,
            'kind' => 'model',
            'idem_class' => 'read_only',
            'idem_key' => 'k',
            'request_hash' => 'hash',
        ];
    }

    /**
     * @return array{id: string, step: int, attempt_no: int, kind: 'publish', idem_class: 'keyed', idem_key: string, request_hash: string}
     */
    private function publishAttempt(): array
    {
        return [
            'id' => 'p',
            'step' => 2,
            'attempt_no' => 1,
            'kind' => 'publish',
            'idem_class' => 'keyed',
            'idem_key' => 'd',
            'request_hash' => 'hash',
        ];
    }

    private function scalar(SqliteBotStore $store, string $sql): string|int|bool|null
    {
        $stmt = $store->pdo()->query($sql);
        self::assertNotFalse($stmt);

        return $stmt->fetchColumn();
    }

    /**
     * @param non-empty-string $expectedColumns
     */
    private function assertUniqueViolation(callable $fn, string $expectedColumns): void
    {
        try {
            $fn();
            self::fail("Expected unique violation on {$expectedColumns}");
        } catch (PDOException $e) {
            self::assertSame(19, $e->errorInfo[1] ?? null, $e->getMessage());
            $detail = is_string($e->errorInfo[2] ?? null) ? $e->errorInfo[2] : '';
            self::assertStringEndsWith($expectedColumns, $detail);
        }
    }
}

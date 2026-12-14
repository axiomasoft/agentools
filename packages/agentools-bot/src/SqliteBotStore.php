<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use DomainException;
use JsonException;
use PDO;
use PDOException;
use PDOStatement;
use RuntimeException;
use Throwable;

/**
 * Durable local 4-table SQLite store enforcing PRAGMA durability and R1-R5 invariants.
 */
final class SqliteBotStore
{
    private const string SCHEMA_SQL = <<<'SQL'
CREATE TABLE IF NOT EXISTS agt_conversations (
    id              TEXT PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    bot_id          TEXT NOT NULL,
    bot_revision    INTEGER NOT NULL CHECK (bot_revision >= 1),
    external_ref    TEXT,
    policy_version  TEXT NOT NULL,
    status          TEXT NOT NULL CHECK (status IN ('active', 'closed', 'archived')),
    next_seq        INTEGER NOT NULL DEFAULT 1 CHECK (next_seq >= 1),
    created_at      TEXT NOT NULL,
    updated_at      TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_conversations_external
    ON agt_conversations (tenant_id, bot_id, external_ref)
    WHERE external_ref IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_messages (
    id              TEXT PRIMARY KEY,
    conversation_id TEXT NOT NULL REFERENCES agt_conversations(id) ON DELETE RESTRICT,
    seq             INTEGER NOT NULL CHECK (seq >= 1),
    role            TEXT NOT NULL CHECK (role IN ('user', 'assistant', 'system', 'tool')),
    body_ref        TEXT NOT NULL,
    source_key      TEXT,
    turn_id         TEXT REFERENCES agt_turns(id) ON DELETE RESTRICT,
    visibility      TEXT NOT NULL DEFAULT 'visible' CHECK (visibility IN ('visible', 'hidden', 'redacted')),
    created_at      TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_seq
    ON agt_messages (conversation_id, seq);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_source_key
    ON agt_messages (conversation_id, source_key)
    WHERE source_key IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_assistant_turn
    ON agt_messages (turn_id)
    WHERE role = 'assistant' AND turn_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_turns (
    id               TEXT PRIMARY KEY,
    bot_id           TEXT NOT NULL,
    bot_revision     INTEGER NOT NULL CHECK (bot_revision >= 1),
    conversation_key TEXT NOT NULL,
    trigger_key      TEXT NOT NULL,
    ordinal          INTEGER NOT NULL CHECK (ordinal >= 1),
    state            TEXT NOT NULL CHECK (state IN (
                         'queued', 'running', 'suspended_approval', 'suspended_budget',
                         'suspended_reconciliation', 'publishing', 'completed', 'failed', 'cancelled'
                     )),
    version          INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
    epoch            INTEGER NOT NULL DEFAULT 1 CHECK (epoch >= 1),
    lease_until      TEXT,
    canon_profile    TEXT NOT NULL DEFAULT 'rfc8785-v1' CHECK (canon_profile IN ('rfc8785-v1', 'legacy-2026-09-untagged')),
    policy_hash      TEXT NOT NULL,
    history_cursor   INTEGER NOT NULL CHECK (history_cursor >= 0),
    delivery_id      TEXT NOT NULL,
    published_ref    TEXT,
    result_hash      TEXT,
    created_at       TEXT NOT NULL,
    updated_at       TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_trigger
    ON agt_turns (bot_id, conversation_key, trigger_key);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_delivery
    ON agt_turns (delivery_id);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_active_serial
    ON agt_turns (bot_id, conversation_key)
    WHERE state IN ('running', 'publishing');

CREATE TABLE IF NOT EXISTS agt_attempts (
    id              TEXT PRIMARY KEY,
    turn_id         TEXT NOT NULL REFERENCES agt_turns(id) ON DELETE RESTRICT,
    step            INTEGER NOT NULL CHECK (step >= 1),
    attempt_no      INTEGER NOT NULL CHECK (attempt_no >= 1),
    kind            TEXT NOT NULL CHECK (kind IN ('model', 'tool', 'publish')),
    idem_class      TEXT NOT NULL CHECK (idem_class IN ('read_only', 'keyed', 'non_idempotent')),
    idem_key        TEXT NOT NULL,
    epoch           INTEGER NOT NULL CHECK (epoch >= 1),
    state           TEXT NOT NULL CHECK (state IN ('fenced', 'succeeded', 'failed', 'unknown', 'reconciled')),
    request_hash    TEXT NOT NULL,
    response_ref    TEXT,
    usage_json      TEXT,
    error_code      TEXT,
    fenced_at       TEXT NOT NULL,
    settled_at      TEXT
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_step_no
    ON agt_attempts (turn_id, step, attempt_no);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_active_step
    ON agt_attempts (turn_id, step)
    WHERE state IN ('fenced', 'unknown');

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_publish_key
    ON agt_attempts (idem_key)
    WHERE kind = 'publish';

CREATE TABLE IF NOT EXISTS agt_hash_verifications (
    record_ref       TEXT PRIMARY KEY,
    verified_profile TEXT NOT NULL CHECK (verified_profile IN ('rfc8785-v1', 'legacy-2026-09-escaped')),
    verified_at      TEXT NOT NULL
) STRICT;
SQL;

    private function __construct(private readonly PDO $pdo)
    {
    }

    /**
     * Open a durable local SQLite connection and install the 4-table schema.
     */
    public static function open(string $path): self
    {
        if ($path === '') {
            throw new DomainException('Empty SQLite database path');
        }

        $pdo = new PDO('sqlite:' . $path, null, null, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_STRINGIFY_FETCHES => false,
            PDO::ATTR_EMULATE_PREPARES => false,
        ]);

        $pdo->exec('PRAGMA foreign_keys = ON');
        $pdo->exec('PRAGMA busy_timeout = 5000');
        $pdo->exec('PRAGMA journal_mode = WAL');
        $pdo->exec('PRAGMA synchronous = FULL');

        $sync = $pdo->query('PRAGMA synchronous');
        $fk = $pdo->query('PRAGMA foreign_keys');
        $journal = $pdo->query('PRAGMA journal_mode');
        if ($sync === false || $fk === false || $journal === false) {
            throw new RuntimeException('SQLite durability settings unavailable');
        }

        $syncVal = (int) $sync->fetchColumn();
        $fkVal = (int) $fk->fetchColumn();
        $journalVal = strtolower((string) $journal->fetchColumn());
        $sync->closeCursor();
        $fk->closeCursor();
        $journal->closeCursor();
        unset($sync, $fk, $journal);
        if ($syncVal !== 2 || $fkVal !== 1 || ($journalVal !== 'wal' && $path !== ':memory:')) {
            throw new RuntimeException('SQLite durability settings unavailable');
        }

        $store = new self($pdo);
        $store->write(static function (PDO $db): void {
            $db->exec(self::SCHEMA_SQL);
        });

        return $store;
    }

    public function pdo(): PDO
    {
        return $this->pdo;
    }

    /**
     * Execute a write transaction using BEGIN IMMEDIATE. Retries SQLITE_BUSY only on BEGIN IMMEDIATE.
     *
     * @template T
     * @param callable(PDO): T $operation
     * @return T
     */
    public function write(callable $operation): mixed
    {
        if ($this->pdo->inTransaction()) {
            throw new RuntimeException('Nested write transaction is not allowed');
        }

        $attempts = 0;
        $deadlineNs = hrtime(true) + 5_000_000_000;
        while (true) {
            try {
                $this->pdo->exec('BEGIN IMMEDIATE');
                break;
            } catch (PDOException $e) {
                if (!$this->isBusyException($e) || hrtime(true) >= $deadlineNs) {
                    throw $e;
                }
                ++$attempts;
                usleep(min(1000 * $attempts, 25000));
            }
        }

        $this->pdo->exec('PRAGMA busy_timeout = 0');
        try {
            $result = $operation($this->pdo);
            $this->pdo->exec('COMMIT');
            return $result;
        } catch (Throwable $e) {
            try {
                $this->pdo->exec('ROLLBACK');
            } catch (Throwable) {
            }
            throw $e;
        } finally {
            try {
                $this->pdo->exec('PRAGMA busy_timeout = 5000');
            } catch (Throwable) {
            }
        }
    }

    public function createConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): void {
        $this->write(function (PDO $pdo) use ($id, $tenantId, $botId, $botRevision, $policyVersion): void {
            $stmt = $pdo->prepare(
                "INSERT INTO agt_conversations
                 (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
                 VALUES (?, ?, ?, ?, ?, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
            );
            $this->execute($stmt, [$id, $tenantId, $botId, $botRevision, $policyVersion]);
        });
    }

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}|null
     */
    public function findConversation(string $id): ?array
    {
        $stmt = $this->pdo->prepare(
            'SELECT bot_id, bot_revision, policy_version, status FROM agt_conversations WHERE id = ?'
        );
        $this->execute($stmt, [$id]);
        /** @var array<string, mixed>|false $row */
        $row = $stmt->fetch();
        if (!is_array($row)) {
            return null;
        }

        return [
            'bot_id' => self::asString($row['bot_id'] ?? null),
            'bot_revision' => self::asInt($row['bot_revision'] ?? null),
            'policy_version' => self::asString($row['policy_version'] ?? null),
            'status' => self::asString($row['status'] ?? null),
        ];
    }

    /**
     * R1: Admit a user message and freeze its sequence as the inclusive history cursor.
     */
    public function admitTurnLocal(
        string $conversation,
        string $trigger,
        string $bodyRef,
        string $policyHash,
        string $turnId,
        string $deliveryId,
    ): string {
        return $this->write(function (PDO $pdo) use ($conversation, $trigger, $bodyRef, $policyHash, $turnId, $deliveryId): string {
            $check = $pdo->prepare(
                "SELECT t.id, (t.policy_hash = ? AND m.body_ref = ?) AS matches
                 FROM agt_turns t
                 JOIN agt_conversations c
                   ON c.id = t.conversation_key AND c.bot_id = t.bot_id
                 LEFT JOIN agt_messages m
                   ON m.conversation_id = c.id AND m.source_key = t.trigger_key
                  AND m.turn_id = t.id AND m.role = 'user'
                 WHERE c.id = ? AND t.trigger_key = ?"
            );
            $this->execute($check, [$policyHash, $bodyRef, $conversation, $trigger]);
            /** @var array<string, mixed>|false $prior */
            $prior = $check->fetch();
            if (is_array($prior)) {
                if (self::asInt($prior['matches'] ?? 0) === 1) {
                    return self::asString($prior['id'] ?? null);
                }
                throw new DomainException('Conflict');
            }

            $seq = $this->nextSeq($pdo, $conversation);

            $insertTurn = $pdo->prepare(
                "INSERT INTO agt_turns
                 (id, bot_id, bot_revision, conversation_key, trigger_key, ordinal, state,
                  canon_profile, policy_hash, history_cursor, delivery_id, created_at, updated_at)
                 SELECT ?, bot_id, bot_revision, id, ?,
                        (SELECT COALESCE(MAX(ordinal), 0) + 1 FROM agt_turns WHERE conversation_key = ?),
                        'queued', 'rfc8785-v1', ?, ?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
                 FROM agt_conversations WHERE id = ?"
            );
            $this->execute($insertTurn, [$turnId, $trigger, $conversation, $policyHash, $seq, $deliveryId, $conversation]);

            $insertMsg = $pdo->prepare(
                "INSERT INTO agt_messages
                 (id, conversation_id, seq, role, body_ref, source_key, turn_id, created_at)
                 VALUES (lower(hex(randomblob(16))), ?, ?, 'user', ?, ?, ?, CURRENT_TIMESTAMP)"
            );
            $this->execute($insertMsg, [$conversation, $seq, $bodyRef, $trigger, $turnId]);

            return $turnId;
        });
    }

    /**
     * R5: Visible local context in sequence order, bounded by the stored admission cursor.
     *
     * @return list<array{seq: int, role: string, body_ref: string}>
     */
    public function history(string $turnId): array
    {
        $stmt = $this->pdo->prepare(
            "SELECT m.seq, m.role, m.body_ref
             FROM agt_messages m
             JOIN agt_turns t ON m.conversation_id = t.conversation_key
             WHERE t.id = ? AND m.seq <= t.history_cursor AND m.visibility = 'visible'
             ORDER BY m.seq"
        );
        $this->execute($stmt, [$turnId]);
        $rows = [];
        foreach ($stmt->fetchAll() as $row) {
            if (!is_array($row)) {
                continue;
            }
            $rows[] = [
                'seq' => self::asInt($row['seq'] ?? null),
                'role' => self::asString($row['role'] ?? null),
                'body_ref' => self::asString($row['body_ref'] ?? null),
            ];
        }

        return $rows;
    }

    /**
     * Claim an unleased or expired turn and quarantine unfinished calls from older epochs.
     *
     * @return array{id: string, version: int, epoch: int}
     */
    public function acquireLease(string $turnId, string $now, string $until): array
    {
        if ($until <= $now) {
            throw new DomainException('Conflict');
        }

        return $this->write(function (PDO $pdo) use ($turnId, $now, $until): array {
            $stmt = $pdo->prepare(
                "UPDATE agt_turns
                 SET epoch = epoch + 1, lease_until = ?, updated_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND (lease_until IS NULL OR lease_until < ?)
                   AND state NOT IN ('completed', 'failed', 'cancelled', 'suspended_reconciliation')
                 RETURNING version, epoch"
            );
            $this->execute($stmt, [$until, $turnId, $now]);
            /** @var array<string, mixed>|false $row */
            $row = $stmt->fetch();
            $stmt->closeCursor();
            if (!is_array($row)) {
                $stateQuery = $pdo->prepare('SELECT state FROM agt_turns WHERE id = ?');
                $this->execute($stateQuery, [$turnId]);
                $turnState = $stateQuery->fetchColumn();
                $stateQuery->closeCursor();
                if ($turnState === 'suspended_reconciliation') {
                    throw new DomainException('suspended_reconciliation');
                }
                throw new DomainException('LeaseBusy');
            }

            $epoch = self::asInt($row['epoch'] ?? null);
            $quarantine = $pdo->prepare(
                "UPDATE agt_attempts SET state = 'unknown'
                 WHERE turn_id = ? AND state = 'fenced' AND epoch < ?"
            );
            $this->execute($quarantine, [$turnId, $epoch]);

            return [
                'id' => $turnId,
                'version' => self::asInt($row['version'] ?? null),
                'epoch' => $epoch,
            ];
        });
    }

    /**
     * R2: Commit the outbound fence row before sending any external bytes.
     *
     * @param array{id: string, version: int, epoch: int} $turn
     * @param array{
     *   id: string,
     *   step: int,
     *   attempt_no: int,
     *   kind: 'model'|'tool'|'publish',
     *   idem_class: 'read_only'|'keyed'|'non_idempotent',
     *   idem_key: string,
     *   request_hash: string
     * } $attempt
     * @return array{id: string, version: int, epoch: int}
     */
    public function fenceAttempt(array $turn, array $attempt): array
    {
        return $this->write(function (PDO $pdo) use ($turn, $attempt): array {
            $state = $attempt['kind'] === 'publish' ? 'publishing' : 'running';
            $next = $this->advance($pdo, $turn, $state);

            $stmt = $pdo->prepare(
                "INSERT INTO agt_attempts
                 (id, turn_id, step, attempt_no, kind, idem_class, idem_key, epoch, state, request_hash, fenced_at)
                 SELECT ?, id, ?, ?, ?, ?, ?, epoch, 'fenced', ?, CURRENT_TIMESTAMP
                 FROM agt_turns
                 WHERE id = ?
                   AND (? <> 'publish' OR (delivery_id = ? AND ? = 'keyed'))"
            );
            $this->execute($stmt, [
                $attempt['id'],
                $attempt['step'],
                $attempt['attempt_no'],
                $attempt['kind'],
                $attempt['idem_class'],
                $attempt['idem_key'],
                $attempt['request_hash'],
                $turn['id'],
                $attempt['kind'],
                $attempt['idem_key'],
                $attempt['idem_class'],
            ]);
            if ($stmt->rowCount() !== 1) {
                throw new DomainException('Conflict');
            }

            return $next;
        });
    }

    /**
     * R3: Record a fenced call's outcome atomically with a version bump, gated on epoch.
     * Unknown outcomes atomically transition the parent turn to `suspended_reconciliation`.
     *
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function settleAttempt(
        array $turn,
        string $attemptId,
        string $outcome,
        ?string $responseRef = null,
        ?string $errorCode = null,
        ?string $usageJson = null,
        ?string $turnState = null,
    ): array {
        if (!in_array($outcome, ['succeeded', 'failed', 'unknown'], true)) {
            throw new DomainException('Conflict');
        }
        $resolvedTurnState = $turnState ?? ($outcome === 'unknown' ? 'suspended_reconciliation' : null);
        if ($resolvedTurnState !== null) {
            if ($resolvedTurnState === 'suspended_reconciliation' && $outcome !== 'unknown') {
                throw new DomainException('Conflict');
            }
            if ($resolvedTurnState === 'failed' && $outcome !== 'failed') {
                throw new DomainException('Conflict');
            }
            if (!in_array($resolvedTurnState, ['failed', 'suspended_reconciliation'], true)) {
                throw new DomainException('Conflict');
            }
        }

        return $this->write(function (PDO $pdo) use ($turn, $attemptId, $outcome, $responseRef, $errorCode, $usageJson, $resolvedTurnState): array {
            $next = $this->advance($pdo, $turn, $resolvedTurnState);

            $stmt = $pdo->prepare(
                "UPDATE agt_attempts
                 SET state = ?, response_ref = ?, error_code = ?, usage_json = ?, settled_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND turn_id = ? AND epoch = ? AND state = 'fenced'
                   AND (kind <> 'publish' OR ? <> 'succeeded')"
            );
            $this->execute($stmt, [
                $outcome,
                $responseRef,
                $errorCode,
                $usageJson,
                $attemptId,
                $turn['id'],
                $turn['epoch'],
                $outcome,
            ]);
            if ($stmt->rowCount() !== 1) {
                throw new DomainException('Conflict');
            }

            return $next;
        });
    }

    /**
     * R4: Commit the assistant message, successful publish attempt, and turn completion atomically.
     *
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function publishLocalAtomic(
        array $turn,
        string $attemptId,
        string $messageId,
        string $bodyRef,
    ): array {
        return $this->write(function (PDO $pdo) use ($turn, $attemptId, $messageId, $bodyRef): array {
            $next = $this->advance($pdo, $turn, 'completed');

            $updateAttempt = $pdo->prepare(
                "UPDATE agt_attempts
                 SET state = 'succeeded', response_ref = ?, settled_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND turn_id = ? AND epoch = ? AND state = 'fenced'
                   AND kind = 'publish' AND idem_key = (SELECT delivery_id FROM agt_turns WHERE id = ?)"
            );
            $this->execute($updateAttempt, [$messageId, $attemptId, $turn['id'], $turn['epoch'], $turn['id']]);
            if ($updateAttempt->rowCount() !== 1) {
                throw new DomainException('Conflict');
            }

            $updateTurn = $pdo->prepare(
                'UPDATE agt_turns SET published_ref = ? WHERE id = ? RETURNING conversation_key'
            );
            $this->execute($updateTurn, [$messageId, $turn['id']]);
            /** @var array<string, mixed>|false $row */
            $row = $updateTurn->fetch();
            $updateTurn->closeCursor();
            if (!is_array($row)) {
                throw new DomainException('Conflict');
            }
            $conversation = self::asString($row['conversation_key'] ?? null);
            $seq = $this->nextSeq($pdo, $conversation);

            $insertMsg = $pdo->prepare(
                "INSERT INTO agt_messages
                 (id, conversation_id, seq, role, body_ref, turn_id, created_at)
                 VALUES (?, ?, ?, 'assistant', ?, ?, CURRENT_TIMESTAMP)"
            );
            $this->execute($insertMsg, [$messageId, $conversation, $seq, $bodyRef, $turn['id']]);

            return $next;
        });
    }

    /**
     * Append the first verified profile. An identical replay preserves the original timestamp.
     */
    public function pinHashVerification(string $recordRef, string $profile): void
    {
        if (!in_array($profile, ['rfc8785-v1', 'legacy-2026-09-escaped'], true)) {
            throw new DomainException('Conflict');
        }

        $this->write(function (PDO $pdo) use ($recordRef, $profile): void {
            $insert = $pdo->prepare(
                'INSERT INTO agt_hash_verifications (record_ref, verified_profile, verified_at)
                 VALUES (?, ?, CURRENT_TIMESTAMP)
                 ON CONFLICT(record_ref) DO NOTHING'
            );
            $this->execute($insert, [$recordRef, $profile]);
            if ($insert->rowCount() === 0) {
                $query = $pdo->prepare('SELECT verified_profile FROM agt_hash_verifications WHERE record_ref = ?');
                $this->execute($query, [$recordRef]);
                $pinned = $query->fetchColumn();
                if ($pinned !== $profile) {
                    throw new DomainException('Conflict');
                }
            }
        });
    }

    /**
     * Return a completed published reply without acquiring a lease.
     *
     * @return array<string, mixed>|null
     */
    public function inspect(string $conversationKey, string $triggerKey): ?array
    {
        $stmt = $this->pdo->prepare(
            "SELECT m.body_ref
             FROM agt_turns t
             JOIN agt_messages m ON m.id = t.published_ref
             WHERE t.conversation_key = ? AND t.trigger_key = ? AND t.state = 'completed'"
        );
        $this->execute($stmt, [$conversationKey, $triggerKey]);
        $body = $stmt->fetchColumn();
        if (!is_string($body)) {
            return null;
        }

        try {
            $decoded = json_decode($body, true, 512, JSON_THROW_ON_ERROR);
        } catch (JsonException $e) {
            throw new RuntimeException('Corrupt published reply JSON', previous: $e);
        }

        if (!is_array($decoded)) {
            throw new RuntimeException('Published reply is not an object');
        }

        /** @var array<string, mixed> $decoded */
        return $decoded;
    }

    /**
     * Look up an already-recorded attempt outcome; throws if already consumed in non-succeeded state.
     */
    public function cachedAttempt(string $attemptId): ?string
    {
        $stmt = $this->pdo->prepare('SELECT state, response_ref FROM agt_attempts WHERE id = ?');
        $this->execute($stmt, [$attemptId]);
        $row = $stmt->fetch();
        if (!is_array($row)) {
            return null;
        }
        if ($row['state'] === 'succeeded' && is_string($row['response_ref'])) {
            return $row['response_ref'];
        }

        throw new DomainException('attempt already consumed');
    }

    /**
     * @return array{now: string, until: string, history_cursor: int}
     */
    public function turnLeaseWindow(string $turnId, int $ttlSeconds): array
    {
        $stmt = $this->pdo->prepare(
            "SELECT datetime('now') AS now_ts, datetime('now', ?) AS until_ts, history_cursor
             FROM agt_turns WHERE id = ?"
        );
        $this->execute($stmt, [sprintf('+%d seconds', max(1, $ttlSeconds)), $turnId]);
        /** @var array<string, mixed>|false $row */
        $row = $stmt->fetch();
        if (!is_array($row)) {
            throw new DomainException('Conflict');
        }

        return [
            'now' => self::asString($row['now_ts'] ?? null),
            'until' => self::asString($row['until_ts'] ?? null),
            'history_cursor' => self::asInt($row['history_cursor'] ?? null),
        ];
    }

    /**
     * Suspend a running turn when lease recovery quarantined an active attempt to `unknown`.
     *
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function suspendTurnIfAttemptUnknown(array $turn, string $attemptId): bool
    {
        return $this->write(function (PDO $pdo) use ($turn, $attemptId): bool {
            $check = $pdo->prepare('SELECT state FROM agt_attempts WHERE id = ? AND turn_id = ?');
            $this->execute($check, [$attemptId, $turn['id']]);
            $state = $check->fetchColumn();
            $check->closeCursor();
            if ($state !== 'unknown') {
                return false;
            }

            $this->advance($pdo, $turn, 'suspended_reconciliation');

            return true;
        });
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function markTurnFailed(array $turn): void
    {
        $this->write(function (PDO $pdo) use ($turn): void {
            $stmt = $pdo->prepare(
                "UPDATE agt_turns
                 SET state = 'failed', version = version + 1, updated_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND epoch = ? AND version = ?"
            );
            $this->execute($stmt, [$turn['id'], $turn['epoch'], $turn['version']]);
        });
    }

    /**
     * Reclaim an expired local publish fence when no assistant message was persisted yet.
     *
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function reclaimLocalPublish(array $turn, string $attemptId, string $requestHash): bool
    {
        return $this->write(function (PDO $pdo) use ($turn, $attemptId, $requestHash): bool {
            $stmt = $pdo->prepare(
                "UPDATE agt_attempts
                 SET state = 'fenced', epoch = ?
                 WHERE id = ? AND state = 'unknown' AND kind = 'publish'
                   AND request_hash = ? AND turn_id = ?
                   AND EXISTS (
                       SELECT 1 FROM agt_turns
                       WHERE id = ? AND epoch = ? AND version = ?
                         AND state = 'publishing' AND published_ref IS NULL
                   )"
            );
            $this->execute($stmt, [
                $turn['epoch'],
                $attemptId,
                $requestHash,
                $turn['id'],
                $turn['id'],
                $turn['epoch'],
                $turn['version'],
            ]);

            return $stmt->rowCount() === 1;
        });
    }

    private function nextSeq(PDO $pdo, string $conversation): int
    {
        $stmt = $pdo->prepare(
            "UPDATE agt_conversations
             SET next_seq = next_seq + 1, updated_at = CURRENT_TIMESTAMP
             WHERE id = ? AND status = 'active'
             RETURNING next_seq - 1"
        );
        $this->execute($stmt, [$conversation]);
        $seq = $stmt->fetchColumn();
        $stmt->closeCursor();
        if ($seq === false) {
            throw new DomainException('Conflict');
        }

        return (int) $seq;
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    private function advance(PDO $pdo, array $turn, ?string $state): array
    {
        $stmt = $pdo->prepare(
            "UPDATE agt_turns
             SET version = version + 1, state = COALESCE(?, state), updated_at = CURRENT_TIMESTAMP
             WHERE id = ? AND version = ? AND epoch = ?
               AND ((state IN ('queued', 'running') AND ? IN ('running', 'publishing'))
                 OR (state IN ('running', 'publishing') AND ? IS NULL)
                 OR (state IN ('running', 'publishing') AND ? IN ('suspended_reconciliation', 'failed'))
                 OR (state = 'publishing' AND ? IN ('publishing', 'completed')))"
        );
        $this->execute($stmt, [
            $state,
            $turn['id'],
            $turn['version'],
            $turn['epoch'],
            $state,
            $state,
            $state,
            $state,
        ]);

        if ($stmt->rowCount() === 0) {
            $check = $pdo->prepare('SELECT version, epoch FROM agt_turns WHERE id = ?');
            $this->execute($check, [$turn['id']]);
            /** @var array<string, mixed>|false $row */
            $row = $check->fetch();
            if (!is_array($row)) {
                throw new DomainException('Conflict');
            }
            if (self::asInt($row['epoch'] ?? null) !== $turn['epoch']) {
                throw new DomainException('StaleEpoch');
            }
            if (self::asInt($row['version'] ?? null) !== $turn['version']) {
                throw new DomainException('StaleVersion');
            }
            throw new DomainException('Conflict');
        }

        return [
            'id' => $turn['id'],
            'version' => $turn['version'] + 1,
            'epoch' => $turn['epoch'],
        ];
    }

    /**
     * @param list<int|string|bool|null> $params
     */
    private function execute(PDOStatement $stmt, array $params): void
    {
        foreach ($params as $index => $value) {
            $param = $index + 1;
            if ($value === null) {
                $stmt->bindValue($param, null, PDO::PARAM_NULL);
            } elseif (is_int($value)) {
                $stmt->bindValue($param, $value, PDO::PARAM_INT);
            } elseif (is_bool($value)) {
                $stmt->bindValue($param, $value ? 1 : 0, PDO::PARAM_INT);
            } else {
                $stmt->bindValue($param, $value, PDO::PARAM_STR);
            }
        }
        $stmt->execute();
    }

    private function isBusyException(PDOException $e): bool
    {
        $driverCode = $e->errorInfo[1] ?? null;
        if ($driverCode === 5 || $driverCode === 6) {
            return true;
        }
        $msg = strtolower($e->getMessage());

        return str_contains($msg, 'database is locked') || str_contains($msg, 'database is busy');
    }

    private static function asInt(mixed $value): int
    {
        if (is_int($value)) {
            return $value;
        }
        if (is_string($value) && preg_match('/^-?\d+$/', $value) === 1) {
            return (int) $value;
        }

        throw new RuntimeException('Expected integer column value');
    }

    private static function asString(mixed $value): string
    {
        if (is_string($value)) {
            return $value;
        }
        if (is_int($value)) {
            return (string) $value;
        }

        throw new RuntimeException('Expected string column value');
    }
}

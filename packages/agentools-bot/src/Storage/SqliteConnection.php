<?php

declare(strict_types=1);

namespace AgenTools\Bot\Storage;

use DomainException;
use PDO;
use PDOException;
use PDOStatement;
use RuntimeException;
use Throwable;

/**
 * Owns the SQLite PDO handle, PRAGMA durability verification, transactional DDL,
 * and BEGIN IMMEDIATE retry discipline (never zeroing busy_timeout mid-transaction).
 */
final class SqliteConnection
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

    public static function open(string $path): self
    {
        if ($path === '' || str_contains($path, "\0") || str_starts_with(strtolower($path), 'file:')) {
            throw new DomainException('Invalid SQLite database path');
        }

        $isNewFile = $path !== ':memory:' && !file_exists($path);
        $pdo = new PDO('sqlite:' . $path, null, null, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_STRINGIFY_FETCHES => false,
            PDO::ATTR_EMULATE_PREPARES => false,
        ]);

        if ($isNewFile && is_file($path)) {
            @chmod($path, 0600);
        }

        $pdo->exec('PRAGMA foreign_keys = ON');
        $pdo->exec('PRAGMA trusted_schema = OFF');
        $pdo->exec('PRAGMA temp_store = MEMORY');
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

        $connection = new self($pdo);
        $connection->write(static function (PDO $db): void {
            $db->exec(self::SCHEMA_SQL);
        });

        return $connection;
    }

    public function pdo(): PDO
    {
        return $this->pdo;
    }

    /**
     * Execute a write transaction using BEGIN IMMEDIATE while preserving busy_timeout=5000
     * so lock upgrades/checkpoints at COMMIT wait cleanly under WAL concurrency.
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

    /**
     * @param list<int|string|bool|null> $params
     */
    public function execute(PDOStatement $stmt, array $params): void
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

    public static function normalizeUtcTimestamp(string $value): string
    {
        $trimmed = trim($value);
        if ($trimmed === '') {
            throw new DomainException('Invalid timestamp');
        }
        try {
            $dt = new \DateTimeImmutable($trimmed, new \DateTimeZone('UTC'));
        } catch (Throwable) {
            throw new DomainException('Invalid timestamp');
        }

        return $dt->setTimezone(new \DateTimeZone('UTC'))->format('Y-m-d\TH:i:s\Z');
    }

    public static function asInt(mixed $value): int
    {
        if (is_int($value)) {
            return $value;
        }
        if (is_string($value) && preg_match('/^-?\d+$/D', $value) === 1) {
            return (int) $value;
        }

        throw new RuntimeException('Expected integer column value');
    }

    public static function asString(mixed $value): string
    {
        if (is_string($value)) {
            return $value;
        }
        if (is_int($value)) {
            return (string) $value;
        }

        throw new RuntimeException('Expected string column value');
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
}

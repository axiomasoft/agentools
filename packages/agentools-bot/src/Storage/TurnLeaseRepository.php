<?php

declare(strict_types=1);

namespace AgenTools\Bot\Storage;

use DomainException;
use PDO;

/**
 * Turn admission, lease window/acquisition with canonical UTC timestamps, and guarded state CAS.
 */
final class TurnLeaseRepository
{
    public function __construct(
        private readonly SqliteConnection $conn,
        private readonly ConversationRepository $conversations,
    ) {
    }

    public function admitTurnLocal(
        string $conversation,
        string $trigger,
        string $bodyRef,
        string $policyHash,
        string $turnId,
        string $deliveryId,
    ): string {
        return $this->conn->write(function (PDO $pdo) use ($conversation, $trigger, $bodyRef, $policyHash, $turnId, $deliveryId): string {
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
            $this->conn->execute($check, [$policyHash, $bodyRef, $conversation, $trigger]);
            /** @var array<string, mixed>|false $prior */
            $prior = $check->fetch();
            if (is_array($prior)) {
                if (SqliteConnection::asInt($prior['matches'] ?? 0) === 1) {
                    return SqliteConnection::asString($prior['id'] ?? null);
                }
                throw new DomainException('Conflict');
            }

            $seq = $this->conversations->nextSeq($pdo, $conversation);

            $insertTurn = $pdo->prepare(
                "INSERT INTO agt_turns
                 (id, bot_id, bot_revision, conversation_key, trigger_key, ordinal, state,
                  canon_profile, policy_hash, history_cursor, delivery_id, created_at, updated_at)
                 SELECT ?, bot_id, bot_revision, id, ?,
                        (SELECT COALESCE(MAX(ordinal), 0) + 1 FROM agt_turns WHERE conversation_key = ?),
                        'queued', 'rfc8785-v1', ?, ?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
                 FROM agt_conversations WHERE id = ?"
            );
            $this->conn->execute($insertTurn, [$turnId, $trigger, $conversation, $policyHash, $seq, $deliveryId, $conversation]);

            $insertMsg = $pdo->prepare(
                "INSERT INTO agt_messages
                 (id, conversation_id, seq, role, body_ref, source_key, turn_id, created_at)
                 VALUES (lower(hex(randomblob(16))), ?, ?, 'user', ?, ?, ?, CURRENT_TIMESTAMP)"
            );
            $this->conn->execute($insertMsg, [$conversation, $seq, $bodyRef, $trigger, $turnId]);

            return $turnId;
        });
    }

    /**
     * Claim an unleased or expired turn using normalized UTC RFC 3339 timestamps
     * so lexical comparison can never invert across space-vs-T separators.
     *
     * @return array{id: string, version: int, epoch: int}
     */
    public function acquireLease(string $turnId, string $now, string $until): array
    {
        $nowUtc = SqliteConnection::normalizeUtcTimestamp($now);
        $untilUtc = SqliteConnection::normalizeUtcTimestamp($until);
        if ($untilUtc <= $nowUtc) {
            throw new DomainException('Conflict');
        }

        return $this->conn->write(function (PDO $pdo) use ($turnId, $nowUtc, $untilUtc): array {
            $stmt = $pdo->prepare(
                "UPDATE agt_turns
                 SET epoch = epoch + 1, lease_until = ?, updated_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND (lease_until IS NULL OR replace(lease_until, ' ', 'T') < ?)
                   AND state NOT IN ('completed', 'failed', 'cancelled', 'suspended_reconciliation')
                 RETURNING version, epoch"
            );
            $this->conn->execute($stmt, [$untilUtc, $turnId, $nowUtc]);
            /** @var array<string, mixed>|false $row */
            $row = $stmt->fetch();
            $stmt->closeCursor();
            if (!is_array($row)) {
                $stateQuery = $pdo->prepare('SELECT state FROM agt_turns WHERE id = ?');
                $this->conn->execute($stateQuery, [$turnId]);
                $turnState = $stateQuery->fetchColumn();
                $stateQuery->closeCursor();
                if ($turnState === 'suspended_reconciliation') {
                    throw new DomainException('suspended_reconciliation');
                }
                throw new DomainException('LeaseBusy');
            }

            $epoch = SqliteConnection::asInt($row['epoch'] ?? null);
            $quarantine = $pdo->prepare(
                "UPDATE agt_attempts SET state = 'unknown'
                 WHERE turn_id = ? AND state = 'fenced' AND epoch < ?"
            );
            $this->conn->execute($quarantine, [$turnId, $epoch]);

            return [
                'id' => $turnId,
                'version' => SqliteConnection::asInt($row['version'] ?? null),
                'epoch' => $epoch,
            ];
        });
    }

    /**
     * @return array{now: string, until: string, history_cursor: int}
     */
    public function turnLeaseWindow(string $turnId, int $ttlSeconds): array
    {
        $stmt = $this->conn->pdo()->prepare(
            "SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now') AS now_ts,
                    strftime('%Y-%m-%dT%H:%M:%SZ', 'now', ?) AS until_ts,
                    history_cursor
             FROM agt_turns WHERE id = ?"
        );
        $this->conn->execute($stmt, [sprintf('+%d seconds', max(1, $ttlSeconds)), $turnId]);
        /** @var array<string, mixed>|false $row */
        $row = $stmt->fetch();
        if (!is_array($row)) {
            throw new DomainException('Conflict');
        }

        return [
            'now' => SqliteConnection::asString($row['now_ts'] ?? null),
            'until' => SqliteConnection::asString($row['until_ts'] ?? null),
            'history_cursor' => SqliteConnection::asInt($row['history_cursor'] ?? null),
        ];
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function markTurnFailed(array $turn): array
    {
        return $this->conn->write(fn (PDO $pdo): array => $this->advance($pdo, $turn, 'failed'));
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function suspendTurnIfAttemptUnknown(array $turn, string $attemptId): bool
    {
        return $this->conn->write(function (PDO $pdo) use ($turn, $attemptId): bool {
            $check = $pdo->prepare('SELECT state FROM agt_attempts WHERE id = ? AND turn_id = ?');
            $this->conn->execute($check, [$attemptId, $turn['id']]);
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
     * @return array{id: string, version: int, epoch: int}
     */
    public function advance(PDO $pdo, array $turn, ?string $state): array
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
        $this->conn->execute($stmt, [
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
            $this->conn->execute($check, [$turn['id']]);
            /** @var array<string, mixed>|false $row */
            $row = $check->fetch();
            if (!is_array($row)) {
                throw new DomainException('Conflict');
            }
            if (SqliteConnection::asInt($row['epoch'] ?? null) !== $turn['epoch']) {
                throw new DomainException('StaleEpoch');
            }
            if (SqliteConnection::asInt($row['version'] ?? null) !== $turn['version']) {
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
}

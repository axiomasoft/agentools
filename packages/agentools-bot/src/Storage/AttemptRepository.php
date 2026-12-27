<?php

declare(strict_types=1);

namespace AgenTools\Bot\Storage;

use DomainException;
use JsonException;
use PDO;
use RuntimeException;

/**
 * Attempt fencing, settlement, reclaim, atomic local publish, and hash-profile pinning.
 */
final class AttemptRepository
{
    public function __construct(
        private readonly SqliteConnection $conn,
        private readonly ConversationRepository $conversations,
        private readonly TurnLeaseRepository $turns,
    ) {
    }

    /**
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
        return $this->conn->write(function (PDO $pdo) use ($turn, $attempt): array {
            $state = $attempt['kind'] === 'publish' ? 'publishing' : 'running';
            $next = $this->turns->advance($pdo, $turn, $state);

            $stmt = $pdo->prepare(
                "INSERT INTO agt_attempts
                 (id, turn_id, step, attempt_no, kind, idem_class, idem_key, epoch, state, request_hash, fenced_at)
                 SELECT ?, id, ?, ?, ?, ?, ?, epoch, 'fenced', ?, CURRENT_TIMESTAMP
                 FROM agt_turns
                 WHERE id = ?
                   AND (? <> 'publish' OR (delivery_id = ? AND ? = 'keyed'))"
            );
            $this->conn->execute($stmt, [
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

        return $this->conn->write(function (PDO $pdo) use ($turn, $attemptId, $outcome, $responseRef, $errorCode, $usageJson, $resolvedTurnState): array {
            $next = $this->turns->advance($pdo, $turn, $resolvedTurnState);

            $stmt = $pdo->prepare(
                "UPDATE agt_attempts
                 SET state = ?, response_ref = ?, error_code = ?, usage_json = ?, settled_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND turn_id = ? AND epoch = ? AND state = 'fenced'
                   AND (kind <> 'publish' OR ? <> 'succeeded')"
            );
            $this->conn->execute($stmt, [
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
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function publishLocalAtomic(
        array $turn,
        string $attemptId,
        string $messageId,
        string $bodyRef,
    ): array {
        return $this->conn->write(function (PDO $pdo) use ($turn, $attemptId, $messageId, $bodyRef): array {
            $next = $this->turns->advance($pdo, $turn, 'completed');

            $updateAttempt = $pdo->prepare(
                "UPDATE agt_attempts
                 SET state = 'succeeded', response_ref = ?, settled_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND turn_id = ? AND epoch = ? AND state = 'fenced'
                   AND kind = 'publish' AND idem_key = (SELECT delivery_id FROM agt_turns WHERE id = ?)"
            );
            $this->conn->execute($updateAttempt, [$messageId, $attemptId, $turn['id'], $turn['epoch'], $turn['id']]);
            if ($updateAttempt->rowCount() !== 1) {
                throw new DomainException('Conflict');
            }

            $updateTurn = $pdo->prepare(
                'UPDATE agt_turns SET published_ref = ? WHERE id = ? RETURNING conversation_key'
            );
            $this->conn->execute($updateTurn, [$messageId, $turn['id']]);
            /** @var array<string, mixed>|false $row */
            $row = $updateTurn->fetch();
            $updateTurn->closeCursor();
            if (!is_array($row)) {
                throw new DomainException('Conflict');
            }
            $conversation = SqliteConnection::asString($row['conversation_key'] ?? null);
            $seq = $this->conversations->nextSeq($pdo, $conversation);

            $insertMsg = $pdo->prepare(
                "INSERT INTO agt_messages
                 (id, conversation_id, seq, role, body_ref, turn_id, created_at)
                 VALUES (?, ?, ?, 'assistant', ?, ?, CURRENT_TIMESTAMP)"
            );
            $this->conn->execute($insertMsg, [$messageId, $conversation, $seq, $bodyRef, $turn['id']]);

            return $next;
        });
    }

    public function pinHashVerification(string $recordRef, string $profile): void
    {
        if (!in_array($profile, ['rfc8785-v1', 'legacy-2026-09-escaped'], true)) {
            throw new DomainException('Conflict');
        }

        $this->conn->write(function (PDO $pdo) use ($recordRef, $profile): void {
            $insert = $pdo->prepare(
                'INSERT INTO agt_hash_verifications (record_ref, verified_profile, verified_at)
                 VALUES (?, ?, CURRENT_TIMESTAMP)
                 ON CONFLICT(record_ref) DO NOTHING'
            );
            $this->conn->execute($insert, [$recordRef, $profile]);
            if ($insert->rowCount() === 0) {
                $query = $pdo->prepare('SELECT verified_profile FROM agt_hash_verifications WHERE record_ref = ?');
                $this->conn->execute($query, [$recordRef]);
                $pinned = $query->fetchColumn();
                if ($pinned !== $profile) {
                    throw new DomainException('Conflict');
                }
            }
        });
    }

    /**
     * @return array<string, mixed>|null
     */
    public function inspect(string $conversationKey, string $triggerKey): ?array
    {
        $stmt = $this->conn->pdo()->prepare(
            "SELECT m.body_ref
             FROM agt_turns t
             JOIN agt_messages m ON m.id = t.published_ref
             WHERE t.conversation_key = ? AND t.trigger_key = ? AND t.state = 'completed'"
        );
        $this->conn->execute($stmt, [$conversationKey, $triggerKey]);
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

    public function cachedAttempt(string $attemptId): ?string
    {
        $stmt = $this->conn->pdo()->prepare('SELECT state, response_ref FROM agt_attempts WHERE id = ?');
        $this->conn->execute($stmt, [$attemptId]);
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
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function reclaimLocalPublish(array $turn, string $attemptId, string $requestHash): bool
    {
        return $this->conn->write(function (PDO $pdo) use ($turn, $attemptId, $requestHash): bool {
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
            $this->conn->execute($stmt, [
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
}

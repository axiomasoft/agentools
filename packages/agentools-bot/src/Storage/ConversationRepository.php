<?php

declare(strict_types=1);

namespace AgenTools\Bot\Storage;

use DomainException;
use PDO;

/**
 * Conversation metadata, sequence allocation, and HistorySource read queries.
 */
final class ConversationRepository
{
    public function __construct(private readonly SqliteConnection $conn)
    {
    }

    public function createConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): void {
        $this->conn->write(function (PDO $pdo) use ($id, $tenantId, $botId, $botRevision, $policyVersion): void {
            $stmt = $pdo->prepare(
                "INSERT INTO agt_conversations
                 (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
                 VALUES (?, ?, ?, ?, ?, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
            );
            $this->conn->execute($stmt, [$id, $tenantId, $botId, $botRevision, $policyVersion]);
        });
    }

    /**
     * Atomically insert-or-read a conversation to prevent first-turn TOCTOU races.
     *
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}
     */
    public function findOrCreateConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): array {
        return $this->conn->write(function (PDO $pdo) use ($id, $tenantId, $botId, $botRevision, $policyVersion): array {
            $insert = $pdo->prepare(
                "INSERT INTO agt_conversations
                 (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
                 VALUES (?, ?, ?, ?, ?, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
                 ON CONFLICT(id) DO NOTHING"
            );
            $this->conn->execute($insert, [$id, $tenantId, $botId, $botRevision, $policyVersion]);

            $existing = $this->findConversationWithPdo($pdo, $id);
            if ($existing === null) {
                throw new DomainException('Conflict');
            }

            return $existing;
        });
    }

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}|null
     */
    public function findConversation(string $id): ?array
    {
        return $this->findConversationWithPdo($this->conn->pdo(), $id);
    }

    public function nextSeq(PDO $pdo, string $conversation): int
    {
        $stmt = $pdo->prepare(
            "UPDATE agt_conversations
             SET next_seq = next_seq + 1, updated_at = CURRENT_TIMESTAMP
             WHERE id = ? AND status = 'active'
             RETURNING next_seq - 1"
        );
        $this->conn->execute($stmt, [$conversation]);
        $seq = $stmt->fetchColumn();
        $stmt->closeCursor();
        if ($seq === false) {
            throw new DomainException('Conflict');
        }

        return (int) $seq;
    }

    /**
     * R5: Visible local context in sequence order, bounded by the stored admission cursor.
     *
     * @return list<array{seq: int, role: string, body_ref: string}>
     */
    public function history(string $turnId): array
    {
        $stmt = $this->conn->pdo()->prepare(
            "SELECT m.seq, m.role, m.body_ref
             FROM agt_messages m
             JOIN agt_turns t ON m.conversation_id = t.conversation_key
             WHERE t.id = ? AND m.seq <= t.history_cursor AND m.visibility = 'visible'
             ORDER BY m.seq"
        );
        $this->conn->execute($stmt, [$turnId]);
        $rows = [];
        foreach ($stmt->fetchAll() as $row) {
            if (!is_array($row)) {
                continue;
            }
            $rows[] = [
                'seq' => SqliteConnection::asInt($row['seq'] ?? null),
                'role' => SqliteConnection::asString($row['role'] ?? null),
                'body_ref' => SqliteConnection::asString($row['body_ref'] ?? null),
            ];
        }

        return $rows;
    }

    /**
     * @return array{history_cursor: int, source_revision: string}
     */
    public function snapshot(string $conversationKey): array
    {
        $stmt = $this->conn->pdo()->prepare(
            'SELECT next_seq, bot_revision FROM agt_conversations WHERE id = ?'
        );
        $this->conn->execute($stmt, [$conversationKey]);
        /** @var array<string, mixed>|false $row */
        $row = $stmt->fetch();
        if (!is_array($row)) {
            throw new DomainException('Conversation not found');
        }

        $cursor = max(0, SqliteConnection::asInt($row['next_seq'] ?? null) - 1);
        $revision = SqliteConnection::asInt($row['bot_revision'] ?? null);

        return [
            'history_cursor' => $cursor,
            'source_revision' => 'local:' . $conversationKey . ':' . $revision,
        ];
    }

    /**
     * @return array{history_cursor: int, source_revision: string, messages: list<array{seq: int, role: string, body_ref: string}>}
     */
    public function read(string $conversationKey, int $historyCursor, string $sourceRevision): array
    {
        $snap = $this->snapshot($conversationKey);
        if (!hash_equals($snap['source_revision'], $sourceRevision) || $historyCursor < 0 || $historyCursor > $snap['history_cursor']) {
            throw new DomainException('History revision mismatch');
        }

        $stmt = $this->conn->pdo()->prepare(
            "SELECT seq, role, body_ref
             FROM agt_messages
             WHERE conversation_id = ? AND seq <= ? AND visibility = 'visible'
             ORDER BY seq ASC"
        );
        $this->conn->execute($stmt, [$conversationKey, $historyCursor]);
        $messages = [];
        foreach ($stmt->fetchAll() as $row) {
            if (!is_array($row)) {
                continue;
            }
            $messages[] = [
                'seq' => SqliteConnection::asInt($row['seq'] ?? null),
                'role' => SqliteConnection::asString($row['role'] ?? null),
                'body_ref' => SqliteConnection::asString($row['body_ref'] ?? null),
            ];
        }

        return [
            'history_cursor' => $historyCursor,
            'source_revision' => $sourceRevision,
            'messages' => $messages,
        ];
    }

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}|null
     */
    private function findConversationWithPdo(PDO $pdo, string $id): ?array
    {
        $stmt = $pdo->prepare(
            'SELECT bot_id, bot_revision, policy_version, status FROM agt_conversations WHERE id = ?'
        );
        $this->conn->execute($stmt, [$id]);
        /** @var array<string, mixed>|false $row */
        $row = $stmt->fetch();
        if (!is_array($row)) {
            return null;
        }

        return [
            'bot_id' => SqliteConnection::asString($row['bot_id'] ?? null),
            'bot_revision' => SqliteConnection::asInt($row['bot_revision'] ?? null),
            'policy_version' => SqliteConnection::asString($row['policy_version'] ?? null),
            'status' => SqliteConnection::asString($row['status'] ?? null),
        ];
    }
}

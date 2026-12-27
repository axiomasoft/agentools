<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Bot\Storage\AttemptRepository;
use AgenTools\Bot\Storage\BotStoreInterface;
use AgenTools\Bot\Storage\ConversationRepository;
use AgenTools\Bot\Storage\SqliteConnection;
use AgenTools\Bot\Storage\TurnLeaseRepository;
use PDO;

/**
 * Durable local 4-table SQLite store facade delegating to cohesive storage repositories.
 */
final class SqliteBotStore implements BotStoreInterface
{
    private readonly SqliteConnection $conn;
    private readonly ConversationRepository $conversations;
    private readonly TurnLeaseRepository $turns;
    private readonly AttemptRepository $attempts;

    private function __construct(SqliteConnection $conn)
    {
        $this->conn = $conn;
        $this->conversations = new ConversationRepository($conn);
        $this->turns = new TurnLeaseRepository($conn, $this->conversations);
        $this->attempts = new AttemptRepository($conn, $this->conversations, $this->turns);
    }

    public static function open(string $path): self
    {
        return new self(SqliteConnection::open($path));
    }

    public function pdo(): PDO
    {
        return $this->conn->pdo();
    }

    /**
     * @template T
     * @param callable(PDO): T $operation
     * @return T
     */
    public function write(callable $operation): mixed
    {
        return $this->conn->write($operation);
    }

    public function createConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): void {
        $this->conversations->createConversation($id, $tenantId, $botId, $botRevision, $policyVersion);
    }

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}
     */
    public function findOrCreateConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): array {
        return $this->conversations->findOrCreateConversation($id, $tenantId, $botId, $botRevision, $policyVersion);
    }

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}|null
     */
    public function findConversation(string $id): ?array
    {
        return $this->conversations->findConversation($id);
    }

    public function admitTurnLocal(
        string $conversation,
        string $trigger,
        string $bodyRef,
        string $policyHash,
        string $turnId,
        string $deliveryId,
    ): string {
        return $this->turns->admitTurnLocal($conversation, $trigger, $bodyRef, $policyHash, $turnId, $deliveryId);
    }

    /**
     * @return list<array{seq: int, role: string, body_ref: string}>
     */
    public function history(string $turnId): array
    {
        return $this->conversations->history($turnId);
    }

    /**
     * @return array{history_cursor: int, source_revision: string}
     */
    public function snapshot(string $conversationKey): array
    {
        return $this->conversations->snapshot($conversationKey);
    }

    /**
     * @return array{history_cursor: int, source_revision: string, messages: list<array{seq: int, role: string, body_ref: string}>}
     */
    public function read(string $conversationKey, int $historyCursor, string $sourceRevision): array
    {
        return $this->conversations->read($conversationKey, $historyCursor, $sourceRevision);
    }

    /**
     * @return array{id: string, version: int, epoch: int}
     */
    public function acquireLease(string $turnId, string $now, string $until): array
    {
        return $this->turns->acquireLease($turnId, $now, $until);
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
        return $this->attempts->fenceAttempt($turn, $attempt);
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
        return $this->attempts->settleAttempt($turn, $attemptId, $outcome, $responseRef, $errorCode, $usageJson, $turnState);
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
        return $this->attempts->publishLocalAtomic($turn, $attemptId, $messageId, $bodyRef);
    }

    public function pinHashVerification(string $recordRef, string $profile): void
    {
        $this->attempts->pinHashVerification($recordRef, $profile);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function inspect(string $conversationKey, string $triggerKey): ?array
    {
        return $this->attempts->inspect($conversationKey, $triggerKey);
    }

    public function cachedAttempt(string $attemptId): ?string
    {
        return $this->attempts->cachedAttempt($attemptId);
    }

    /**
     * @return array{now: string, until: string, history_cursor: int}
     */
    public function turnLeaseWindow(string $turnId, int $ttlSeconds): array
    {
        return $this->turns->turnLeaseWindow($turnId, $ttlSeconds);
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function suspendTurnIfAttemptUnknown(array $turn, string $attemptId): bool
    {
        return $this->turns->suspendTurnIfAttemptUnknown($turn, $attemptId);
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function markTurnFailed(array $turn): array
    {
        return $this->turns->markTurnFailed($turn);
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function reclaimLocalPublish(array $turn, string $attemptId, string $requestHash): bool
    {
        return $this->attempts->reclaimLocalPublish($turn, $attemptId, $requestHash);
    }
}

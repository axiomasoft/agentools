<?php

declare(strict_types=1);

namespace AgenTools\Bot\Storage;

use AgenTools\Ports\HistorySource;

/**
 * Contract for durable bot turn/conversation/attempt persistence.
 */
interface BotStoreInterface extends HistorySource
{
    public function createConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): void;

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}
     */
    public function findOrCreateConversation(
        string $id,
        string $tenantId,
        string $botId,
        int $botRevision,
        string $policyVersion,
    ): array;

    /**
     * @return array{bot_id: string, bot_revision: int, policy_version: string, status: string}|null
     */
    public function findConversation(string $id): ?array;

    public function admitTurnLocal(
        string $conversation,
        string $trigger,
        string $bodyRef,
        string $policyHash,
        string $turnId,
        string $deliveryId,
    ): string;

    /**
     * @return list<array{seq: int, role: string, body_ref: string}>
     */
    public function history(string $turnId): array;

    /**
     * @return array{id: string, version: int, epoch: int}
     */
    public function acquireLease(string $turnId, string $now, string $until): array;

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
    public function fenceAttempt(array $turn, array $attempt): array;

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
    ): array;

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function publishLocalAtomic(
        array $turn,
        string $attemptId,
        string $messageId,
        string $bodyRef,
    ): array;

    public function pinHashVerification(string $recordRef, string $profile): void;

    /**
     * @return array<string, mixed>|null
     */
    public function inspect(string $conversationKey, string $triggerKey): ?array;

    public function cachedAttempt(string $attemptId): ?string;

    /**
     * @return array{now: string, until: string, history_cursor: int}
     */
    public function turnLeaseWindow(string $turnId, int $ttlSeconds): array;

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function suspendTurnIfAttemptUnknown(array $turn, string $attemptId): bool;

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     * @return array{id: string, version: int, epoch: int}
     */
    public function markTurnFailed(array $turn): array;

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    public function reclaimLocalPublish(array $turn, string $attemptId, string $requestHash): bool;
}

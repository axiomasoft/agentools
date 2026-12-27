<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Bot\Storage\BotStoreInterface;
use AgenTools\Contracts\Clock;
use AgenTools\Decider\Decider;
use AgenTools\Decider\PolicySnapshot;
use AgenTools\Decider\RunEvent;
use AgenTools\Decider\RunPhase;
use AgenTools\Decider\RunState;
use AgenTools\Schema\HashProfileVerifier;
use DomainException;
use RuntimeException;
use Throwable;

/**
 * Local durable bot turn runner orchestrating R1-R5 over BotStoreInterface and AgenTools\Decider.
 */
final class BotRunner
{
    public function __construct(
        private readonly CompiledBotSpec $bot,
        private readonly BotStoreInterface $store,
        private readonly ?Clock $clock = null,
        private readonly string $tenantId = 'local',
    ) {
        if ($this->tenantId === '') {
            throw new DomainException('invalid_tenant_id');
        }
    }

    /**
     * @return array<string, mixed>|null
     */
    public function inspect(string $conversation, string $triggerKey): ?array
    {
        return $this->store->inspect($conversation, $triggerKey);
    }

    /**
     * @return array<string, mixed>
     */
    public function run(string $conversation, string $triggerKey, string $body): array
    {
        $spec = $this->bot->spec;
        $policyHash = $this->bot->policyHash;
        $hasher = new HashProfileVerifier();
        $nowMs = $this->nowMs();

        $turnId = $hasher->hashV1($this->tenantId, 'bot.turn', [$spec->bot, $conversation, $triggerKey]);
        $deliveryId = Decider::deriveDeliveryId($turnId);

        $existing = $this->store->findOrCreateConversation(
            $conversation,
            $this->tenantId,
            $spec->bot,
            $spec->revision,
            $policyHash,
        );
        if ($existing['bot_id'] !== $spec->bot || $existing['bot_revision'] !== $spec->revision) {
            throw new DomainException('Conflict');
        }

        $id = $this->store->admitTurnLocal($conversation, $triggerKey, $body, $policyHash, $turnId, $deliveryId);
        $published = $this->store->inspect($conversation, $triggerKey);
        if ($published !== null) {
            return $published;
        }

        $ttlSeconds = intdiv($spec->limits['max_wall_ms'], 1000) + 10;
        $window = $this->store->turnLeaseWindow($id, $ttlSeconds);
        $turn = $this->store->acquireLease($id, $window['now'], $window['until']);

        $messages = $this->loadHistoryMessages($id);

        foreach ($spec->tools as $index => $toolName) {
            $toolAttemptId = Decider::deriveAttemptId($turnId, $index, 0);
            $savedTool = $this->readCachedAttempt($turn, $toolAttemptId);
            if ($savedTool !== null) {
                $content = json_decode($savedTool, true, 512, JSON_THROW_ON_ERROR);
            } else {
                $toolHash = $hasher->hashV1($this->tenantId, 'tool.read', [$toolName, $body]);
                $turn = $this->store->fenceAttempt($turn, [
                    'id' => $toolAttemptId,
                    'step' => $index + 1,
                    'attempt_no' => 1,
                    'kind' => 'tool',
                    'idem_class' => 'read_only',
                    'idem_key' => $toolAttemptId,
                    'request_hash' => $toolHash,
                ]);
                try {
                    $content = ($this->bot->tools[$toolName])($body);
                } catch (Throwable $e) {
                    $this->store->settleAttempt($turn, $toolAttemptId, 'failed', null, 'tool_exception', null, 'failed');
                    throw $e;
                }
                $encodedTool = json_encode($content, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
                $turn = $this->store->settleAttempt($turn, $toolAttemptId, 'succeeded', $encodedTool);
            }
            $messages[] = ['role' => 'tool', 'name' => $toolName, 'content' => $content];
        }

        $step = count($spec->tools);
        $modelAttemptId = Decider::deriveAttemptId($turnId, $step, 0);
        $epoch = $turn['epoch'];

        $policy = new PolicySnapshot(
            policy_hash: $policyHash,
            required_guards: $spec->guards,
            max_steps: $spec->limits['max_steps'],
            requires_budget: false,
        );
        $runState = new RunState(
            turn_id: $turnId,
            phase: new RunPhase('running', ['step' => $step]),
            version: $turn['version'],
            epoch: $epoch,
            policy_hash: $policyHash,
            history_cursor: $window['history_cursor'],
            budget_reserved: false,
            active_attempt: null,
            guards_passed: [],
        );

        $totalMs = $spec->limits['max_wall_ms'];
        $request = [
            'attempt_id' => $modelAttemptId,
            'content_version' => $spec->instructionsRef,
            'route' => $spec->model,
            'data_region' => 'local',
            'messages' => $messages,
            'tools' => $spec->tools,
            'limits' => [
                'ttfb_ms' => min($totalMs, 5000),
                'total_ms' => $totalMs,
                'max_output_tokens' => $spec->limits['reserved_output_tokens'],
                'max_cost_minor' => 0,
            ],
        ];
        $request['request_hash'] = $hasher->hashV1($this->tenantId, 'model.request', $request);

        $dispatch = Decider::decide(
            $runState,
            new RunEvent('context_compiled', ['context_hash' => $request['request_hash']]),
            $policy,
            $nowMs,
        );
        $dispatchIntent = $dispatch->intents[0] ?? null;
        if ($dispatchIntent === null || $dispatchIntent->intent !== 'dispatch' || ($dispatchIntent->data['attempt_id'] ?? null) !== $modelAttemptId) {
            throw new DomainException('dispatch denied');
        }

        $savedModel = $this->readCachedAttempt($turn, $modelAttemptId);
        if ($savedModel === null) {
            $turn = $this->store->fenceAttempt($turn, [
                'id' => $modelAttemptId,
                'step' => $step + 1,
                'attempt_no' => 1,
                'kind' => 'model',
                'idem_class' => 'read_only',
                'idem_key' => $modelAttemptId,
                'request_hash' => $request['request_hash'],
            ]);

            $outcome = $this->bot->model->invokeOnce($request);
            if ($outcome['status'] !== 'completed') {
                $attemptState = $outcome['status'] === 'uncertain_after_send' ? 'unknown' : 'failed';
                $errorCode = $outcome['status'] === 'uncertain_after_send'
                    ? (string) ($outcome['cause'] ?? 'uncertain_after_send')
                    : (string) ($outcome['error_code'] ?? 'refused_before_send');
                $turnState = $attemptState === 'unknown' ? 'suspended_reconciliation' : 'failed';
                $this->store->settleAttempt($turn, $modelAttemptId, $attemptState, null, $errorCode, null, $turnState);
                throw new RuntimeException("{$attemptState}: {$errorCode}");
            }

            $usageJson = is_array($outcome['usage'] ?? null)
                ? json_encode($outcome['usage'], JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES)
                : null;
            $savedModel = json_encode(
                ['is_scripted' => $this->bot->scripted, 'outcome' => $outcome],
                JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES,
            );
            $turn = $this->store->settleAttempt($turn, $modelAttemptId, 'succeeded', $savedModel, null, $usageJson);
        }

        $decodedReply = json_decode($savedModel, true, 512, JSON_THROW_ON_ERROR);
        if (!is_array($decodedReply)) {
            throw new RuntimeException('Corrupt model receipt JSON');
        }
        $receiptHash = $hasher->hashV1($this->tenantId, 'model.receipt', $decodedReply);

        $decision = Decider::decide(
            $dispatch->next_state,
            new RunEvent('effect_settled', [
                'attempt_id' => $modelAttemptId,
                'epoch' => $epoch,
                'outcome' => ['status' => 'succeeded', 'receipt_hash' => $receiptHash],
            ]),
            $policy,
            $nowMs,
        );
        $publishAttempt = $decision->next_state->active_attempt;
        if (
            $publishAttempt === null
            || $publishAttempt->state !== 'fenced'
            || ($publishAttempt->data['kind'] ?? null) !== 'publish'
        ) {
            throw new DomainException('publication denied');
        }

        $publishAttemptId = $publishAttempt->data['attempt_id'] ?? null;
        $publishRequestHash = $publishAttempt->data['request_hash'] ?? null;
        $publishIdemKey = $publishAttempt->data['idem_key'] ?? null;
        if (!is_string($publishAttemptId) || !is_string($publishRequestHash) || !is_string($publishIdemKey)) {
            throw new DomainException('publication denied');
        }

        if (!$this->store->reclaimLocalPublish($turn, $publishAttemptId, $publishRequestHash)) {
            $turn = $this->store->fenceAttempt($turn, [
                'id' => $publishAttemptId,
                'step' => $step + 2,
                'attempt_no' => 1,
                'kind' => 'publish',
                'idem_class' => 'keyed',
                'idem_key' => $publishIdemKey,
                'request_hash' => $publishRequestHash,
            ]);
        }

        $this->store->publishLocalAtomic($turn, $publishAttemptId, $deliveryId, $savedModel);

        /** @var array<string, mixed> $decodedReply */
        return $decodedReply;
    }

    private function nowMs(): int
    {
        if ($this->clock === null) {
            return 0;
        }
        $now = $this->clock->now();
        return $now->getTimestamp() * 1000 + intdiv((int) $now->format('u'), 1000);
    }

    /**
     * @param array{id: string, version: int, epoch: int} $turn
     */
    private function readCachedAttempt(array $turn, string $attemptId): ?string
    {
        try {
            return $this->store->cachedAttempt($attemptId);
        } catch (DomainException $e) {
            $this->store->suspendTurnIfAttemptUnknown($turn, $attemptId);
            throw $e;
        }
    }

    /**
     * @return list<array{role: string, content: mixed}>
     */
    private function loadHistoryMessages(string $turnId): array
    {
        if ($this->bot->spec->history !== 'local' || $this->bot->historySource !== null) {
            throw new DomainException('missing_host_port: history');
        }
        $rows = $this->store->history($turnId);

        $messages = [];
        foreach ($rows as $row) {
            $content = $row['role'] === 'assistant'
                ? json_decode($row['body_ref'], true, 512, JSON_THROW_ON_ERROR)
                : $row['body_ref'];
            $messages[] = ['role' => $row['role'], 'content' => $content];
        }

        return $messages;
    }
}

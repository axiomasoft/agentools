<?php

declare(strict_types=1);

namespace AgenTools\Decider;

/**
 * Pure deterministic turn/attempt/publish state machine.
 */
final class Decider
{
    public static function deriveAttemptId(string $turnId, int $step, int $attemptNo): string
    {
        return 'att_' . substr(hash('sha256', "agentools/id;attempt;{$turnId};{$step};{$attemptNo}"), 0, 26);
    }

    public static function deriveDeliveryId(string $turnId): string
    {
        return 'dlv_' . substr(hash('sha256', "agentools/id;publish;{$turnId}"), 0, 26);
    }

    /**
     * Re-fence the original journal request before consuming its recovery dispatch.
     * Budgeted model retries receive their dispatch only after re-admission.
     */
    public static function fenceRetry(RunState $state, AttemptState $original, PolicySnapshot $policy, int $attemptNo): Decision
    {
        $a = $original->data;
        $reject = new DecisionError('active_attempt_conflict', $state->phase->phase);
        if ($state->active_attempt?->state !== 'unknown' || $original->state !== 'fenced'
            || $state->active_attempt->data['attempt_id'] !== $a['attempt_id'] || $a['epoch'] > $state->epoch
            || $a['request_hash'] === '' || !in_array($state->phase->phase, ['running', 'publishing'], true)
            || $state->policy_hash !== $policy->policy_hash) {
            throw $reject;
        }
        $out = [];
        if ($a['idem_class'] === IdempotencyClass::ReadOnly->value) {
            if ($attemptNo < 0 || $attemptNo >= 4294967295) {
                throw $reject;
            }
            $a['attempt_id'] = self::deriveAttemptId($state->turn_id, self::running($state), $attemptNo + 1);
            $a['idem_key'] = $a['attempt_id'];
            if ($a['kind'] === AttemptKind::Model->value && $policy->requires_budget) {
                if (!$state->budget_reserved) {
                    throw new DecisionError('budget_not_reserved', $state->phase->phase);
                }
                $out[] = new Intent('dispatch', ['attempt_id' => $a['attempt_id']]);
            }
        } elseif ($a['idem_class'] !== IdempotencyClass::Keyed->value || $a['idem_key'] === '') {
            throw $reject;
        }
        $a['epoch'] = $state->epoch;
        $next = clone $state;
        $next->version++;
        $next->active_attempt = new AttemptState('fenced', $a);
        return new Decision($state->version, $next, $out, $policy->policy_hash);
    }

    public static function decide(
        RunState $state,
        RunEvent $event,
        PolicySnapshot $policy,
        int $nowMs,
        int $attemptNo = 0,
        bool $queryable = false,
        ?int $grantVersion = null,
    ): Decision {
        $s = clone $state;
        $phase = $s->phase->phase;
        $e = $event->data;

        if (($event->type === 'lease_acquired' && (!is_int($e['epoch'] ?? null) || $e['epoch'] <= $s->epoch))
            || (in_array($event->type, ['effect_settled', 'effect_outcome_unknown'], true) && (!is_int($e['epoch'] ?? null) || $e['epoch'] !== $s->epoch))) {
            throw new DecisionError('stale_epoch', $phase);
        }
        if ($phase === 'terminal') {
            throw new DecisionError('terminal_state_immutable', $phase);
        }
        if ($s->policy_hash !== '' && $s->policy_hash !== $policy->policy_hash) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        $s->policy_hash = $policy->policy_hash;
        $s->version++;

        $intent = match ($event->type) {
            'turn_admitted' => self::onTurnAdmitted($s, $e, $policy, $phase),
            'lease_acquired' => self::onLeaseAcquired($s, $e, $policy, $attemptNo, $queryable, $phase),
            'context_compiled' => self::onContextCompiled($s, $e, $policy, $phase),
            'budget_reserved' => self::onBudgetReserved($s),
            'budget_denied' => self::onBudgetDenied($s, $e, $phase),
            'effect_settled' => self::onEffectSettled($s, $e, $policy, $phase),
            'effect_outcome_unknown' => self::onEffectOutcomeUnknown($s, $e, $policy, $attemptNo, $queryable, $phase),
            'query_resolved' => self::onQueryResolved($s, $e, $phase),
            'guard_evaluated' => self::onGuardEvaluated($s, $e, $policy, $phase),
            'approval_decided' => self::onApprovalDecided($s, $e, $grantVersion, $phase),
            'cancel_requested' => self::onCancelRequested($s, $e, $phase),
            'tick' => self::onTick($e, $nowMs, $phase),
            default => throw new DecisionError('unexpected_event_for_phase', $phase),
        };

        return new Decision($state->version, $s, $intent === null ? [] : [$intent], $s->policy_hash);
    }

    /** @param array<string, mixed> $e */
    private static function onTurnAdmitted(RunState $s, array $e, PolicySnapshot $policy, string $phase): null
    {
        if ($phase !== 'queued' || ($e['policy_hash'] ?? null) !== $policy->policy_hash || !is_int($e['history_cursor'] ?? null)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        $s->history_cursor = $e['history_cursor'];
        $s->phase = new RunPhase('running', ['step' => 0]);
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onLeaseAcquired(RunState $s, array $e, PolicySnapshot $policy, int $attemptNo, bool $queryable, string $phase): ?Intent
    {
        $epoch = self::requireInt($e, 'epoch', $phase);
        $s->epoch = $epoch;
        $a = $s->active_attempt->data ?? [];
        if ($s->active_attempt?->state === 'fenced' && is_int($a['epoch'] ?? null) && $a['epoch'] < $s->epoch) {
            return self::recover($s, 'LeaseLost', $policy, $attemptNo, $queryable);
        }
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onContextCompiled(RunState $s, array $e, PolicySnapshot $policy, string $phase): Intent
    {
        $step = self::running($s);
        self::idle($s);
        if ($step >= $policy->max_steps) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        $contextHash = self::requireString($e, 'context_hash', $phase);
        $s->guards_passed = [];
        if ($policy->requires_budget && !$s->budget_reserved) {
            return new Intent('reserve_budget');
        }
        $id = self::deriveAttemptId($s->turn_id, $step, 0);
        $s->active_attempt = new AttemptState('fenced', [
            'attempt_id' => $id,
            'epoch' => $s->epoch,
            'kind' => AttemptKind::Model->value,
            'idem_class' => IdempotencyClass::ReadOnly->value,
            'idem_key' => $id,
            'request_hash' => $contextHash,
        ]);
        return new Intent('dispatch', ['attempt_id' => $id]);
    }

    private static function onBudgetReserved(RunState $s): null
    {
        if (($s->phase->data['reason'] ?? null) === 'budget') {
            $s->phase = new RunPhase('running', ['step' => 0]);
        }
        self::running($s);
        $s->budget_reserved = true;
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onBudgetDenied(RunState $s, array $e, string $phase): Intent
    {
        self::running($s);
        self::idle($s);
        $s->budget_reserved = false;
        $s->phase = new RunPhase('suspended', ['reason' => 'budget']);
        return new Intent('emit_status', ['code' => self::requireString($e, 'code', $phase)]);
    }

    /** @param array<string, mixed> $e */
    private static function onEffectSettled(RunState $s, array $e, PolicySnapshot $policy, string $phase): ?Intent
    {
        self::assertActiveAttemptMatches($s, $e, 'fenced', $phase);
        $outcome = self::requireArray($e, 'outcome', $phase);
        $attemptId = self::requireString($e, 'attempt_id', $phase);
        $s->active_attempt = new AttemptState('settled', ['attempt_id' => $attemptId, 'outcome' => $outcome]);
        if (($outcome['status'] ?? null) === 'failed') {
            $s->phase = new RunPhase('terminal', ['outcome' => 'failed', 'code' => self::requireString($outcome, 'code', $phase)]);
            return null;
        }
        $receiptHash = $outcome['receipt_hash'] ?? null;
        if (!is_string($receiptHash)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        if ($phase === 'publishing') {
            $s->phase = self::completedPhase($s->turn_id, $receiptHash);
            return null;
        }
        $s->phase = new RunPhase('running', ['step' => self::running($s) + 1]);
        $s->guards_passed = [];
        return $policy->required_guards === [] ? self::publish($s, $policy) : null;
    }

    /** @param array<string, mixed> $e */
    private static function onEffectOutcomeUnknown(RunState $s, array $e, PolicySnapshot $policy, int $attemptNo, bool $queryable, string $phase): ?Intent
    {
        self::assertActiveAttemptMatches($s, $e, 'fenced', $phase);
        $cause = self::requireString($e, 'cause', $phase);
        return self::recover($s, $cause, $policy, $attemptNo, $queryable);
    }

    /** @param array<string, mixed> $e */
    private static function onQueryResolved(RunState $s, array $e, string $phase): null
    {
        $attemptId = self::requireString($e, 'attempt_id', $phase);
        $a = $s->active_attempt->data ?? [];
        if ($s->active_attempt?->state !== 'unknown' || ($a['attempt_id'] ?? null) !== $attemptId) {
            throw new DecisionError('active_attempt_conflict', $phase);
        }
        $outcome = self::requireArray($e, 'outcome', $phase);
        $s->active_attempt = new AttemptState('reconciled', ['attempt_id' => $attemptId, 'outcome' => $outcome]);
        if ($phase === 'publishing' && ($outcome['status'] ?? null) === 'found') {
            $receiptHash = $outcome['receipt_hash'] ?? null;
            if (!is_string($receiptHash)) {
                throw new DecisionError('unexpected_event_for_phase', $phase);
            }
            $s->phase = self::completedPhase($s->turn_id, $receiptHash);
        } elseif ($phase === 'publishing') {
            $s->phase = new RunPhase('suspended', ['reason' => 'reconciliation', 'attempt_id' => $attemptId]);
        } elseif (($s->phase->data['reason'] ?? null) === 'reconciliation') {
            $s->phase = new RunPhase('running', ['step' => 0]);
        }
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onGuardEvaluated(RunState $s, array $e, PolicySnapshot $policy, string $phase): ?Intent
    {
        self::running($s);
        self::idle($s);
        $guard = $e['guard'] ?? null;
        if (!is_string($guard) || !in_array($guard, $policy->required_guards, true)) {
            throw new DecisionError('required_guard_missing', $phase);
        }
        if (($e['passed'] ?? false) === true) {
            if (!in_array($guard, $s->guards_passed, true)) {
                $s->guards_passed[] = $guard;
            }
            return self::publish($s, $policy);
        }
        $s->guards_passed = array_values(array_diff($s->guards_passed, [$guard]));
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onApprovalDecided(RunState $s, array $e, ?int $grantVersion, string $phase): null
    {
        if ($phase !== 'suspended' || ($s->phase->data['reason'] ?? null) !== 'approval'
            || ($s->phase->data['proposal_id'] ?? null) !== ($e['proposal_id'] ?? null)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        if ($grantVersion === null || $grantVersion !== ($e['grant_version'] ?? null)) {
            throw new DecisionError('grant_version_mismatch', $phase);
        }
        $decision = self::requireString($e, 'decision', $phase);
        $s->phase = match ($decision) {
            'approve' => new RunPhase('running', ['step' => 0]),
            'reject', 'revoke' => new RunPhase('terminal', ['outcome' => 'cancelled', 'reason' => $decision]),
            default => throw new DecisionError('unexpected_event_for_phase', $phase),
        };
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onCancelRequested(RunState $s, array $e, string $phase): null
    {
        self::idle($s);
        $s->phase = new RunPhase('terminal', ['outcome' => 'cancelled', 'reason' => self::requireString($e, 'reason', $phase)]);
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function onTick(array $e, int $nowMs, string $phase): ?Intent
    {
        $eventNow = self::requireInt($e, 'now_ms', $phase);
        return $eventNow > $nowMs ? new Intent('schedule_wake', ['at_ms' => $eventNow]) : null;
    }

    private static function completedPhase(string $turnId, string $resultHash): RunPhase
    {
        return new RunPhase('terminal', [
            'outcome' => 'completed',
            'delivery_id' => self::deriveDeliveryId($turnId),
            'result_hash' => $resultHash,
        ]);
    }

    private static function running(RunState $s): int
    {
        $step = $s->phase->data['step'] ?? null;
        if ($s->phase->phase !== 'running' || !is_int($step)) {
            throw new DecisionError('unexpected_event_for_phase', $s->phase->phase);
        }
        return $step;
    }

    private static function idle(RunState $s): void
    {
        if (in_array($s->active_attempt?->state, ['fenced', 'unknown'], true)) {
            throw new DecisionError('active_attempt_conflict', $s->phase->phase);
        }
    }

    private static function publish(RunState $s, PolicySnapshot $policy): ?Intent
    {
        if (array_diff($policy->required_guards, $s->guards_passed) !== []) {
            return null;
        }
        $step = self::running($s);
        self::idle($s);
        if ($policy->requires_budget && !$s->budget_reserved) {
            throw new DecisionError('budget_not_reserved', 'running');
        }
        $delivery = self::deriveDeliveryId($s->turn_id);
        $content = $s->turn_id;
        if ($s->active_attempt !== null) {
            $outcome = $s->active_attempt->data['outcome'] ?? null;
            if (!is_array($outcome) || !is_string($outcome['receipt_hash'] ?? null)) {
                throw new DecisionError('unexpected_event_for_phase', 'running');
            }
            $content = $outcome['receipt_hash'];
        }
        $s->phase = new RunPhase('publishing');
        $s->active_attempt = new AttemptState('fenced', [
            'attempt_id' => self::deriveAttemptId($s->turn_id, $step, 0),
            'epoch' => $s->epoch,
            'kind' => AttemptKind::Publish->value,
            'idem_class' => IdempotencyClass::Keyed->value,
            'idem_key' => $delivery,
            'request_hash' => 'sha-256:' . hash('sha256', $content),
        ]);
        return new Intent('publish', ['delivery_id' => $delivery, 'content_ref' => $content]);
    }

    private static function recover(RunState $s, string $cause, PolicySnapshot $policy, int $attemptNo, bool $queryable): ?Intent
    {
        $a = $s->active_attempt?->data;
        if (!is_string($a['attempt_id'] ?? null) || !is_string($a['idem_class'] ?? null)) {
            throw new DecisionError('active_attempt_conflict', $s->phase->phase);
        }
        $id = $a['attempt_id'];
        $class = IdempotencyClass::tryFrom($a['idem_class'])
            ?? throw new DecisionError('active_attempt_conflict', $s->phase->phase);
        $s->active_attempt = new AttemptState('unknown', ['attempt_id' => $id, 'cause' => $cause]);
        if ($class === IdempotencyClass::ReadOnly) {
            if (($a['kind'] ?? null) === AttemptKind::Model->value && $policy->requires_budget) {
                $s->budget_reserved = false;
                return new Intent('reserve_budget');
            }
            if ($attemptNo >= 4294967295) {
                throw new DecisionError('active_attempt_conflict', $s->phase->phase);
            }
            return new Intent('dispatch', ['attempt_id' => self::deriveAttemptId($s->turn_id, self::running($s), $attemptNo + 1)]);
        }
        if ($class === IdempotencyClass::Keyed && ($a['idem_key'] ?? '') !== '') {
            return new Intent('dispatch', ['attempt_id' => $id]);
        }
        if ($queryable) {
            return new Intent('query', ['attempt_id' => $id]);
        }
        $s->phase = new RunPhase('suspended', ['reason' => 'reconciliation', 'attempt_id' => $id]);
        return null;
    }

    /** @param array<string, mixed> $e */
    private static function assertActiveAttemptMatches(RunState $s, array $e, string $expectedState, string $phase): void
    {
        $a = $s->active_attempt->data ?? [];
        if ($s->active_attempt?->state !== $expectedState
            || ($a['attempt_id'] ?? null) !== ($e['attempt_id'] ?? null)
            || ($a['epoch'] ?? null) !== ($e['epoch'] ?? null)) {
            throw new DecisionError('active_attempt_conflict', $phase);
        }
    }

    /** @param array<string, mixed> $data */
    private static function requireString(array $data, string $key, string $phase): string
    {
        $value = $data[$key] ?? null;
        if (!is_string($value)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        return $value;
    }

    /** @param array<string, mixed> $data */
    private static function requireInt(array $data, string $key, string $phase): int
    {
        $value = $data[$key] ?? null;
        if (!is_int($value)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        return $value;
    }

    /**
     * @param array<string, mixed> $data
     * @return array<string, mixed>
     */
    private static function requireArray(array $data, string $key, string $phase): array
    {
        $value = $data[$key] ?? null;
        if (!is_array($value)) {
            throw new DecisionError('unexpected_event_for_phase', $phase);
        }
        /** @var array<string, mixed> $value */
        return $value;
    }
}

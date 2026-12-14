<?php

declare(strict_types=1);

namespace AgenTools\Decider;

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
            'attempt_id' => self::deriveAttemptId($s->turn_id, $step, 0), 'epoch' => $s->epoch,
            'kind' => AttemptKind::Publish->value, 'idem_class' => IdempotencyClass::Keyed->value,
            'idem_key' => $delivery, 'request_hash' => 'sha-256:' . hash('sha256', $content),
        ]);
        return new Intent('publish', ['delivery_id' => $delivery, 'content_ref' => $content]);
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
        $a = $s->active_attempt->data ?? [];
        $reject = static fn (string $code = 'unexpected_event_for_phase') => new DecisionError($code, $phase);
        if (($event->type === 'lease_acquired' && $e['epoch'] <= $s->epoch)
            || (in_array($event->type, ['effect_settled', 'effect_outcome_unknown'], true) && $e['epoch'] !== $s->epoch)) {
            throw $reject('stale_epoch');
        }
        if ($phase === 'terminal') {
            throw $reject('terminal_state_immutable');
        }
        if ($s->policy_hash !== '' && $s->policy_hash !== $policy->policy_hash) {
            throw $reject();
        }
        $s->policy_hash = $policy->policy_hash;
        $s->version++;
        $intent = null;
        $completed = static fn (string $hash) => new RunPhase('terminal', [
            'outcome' => 'completed', 'delivery_id' => self::deriveDeliveryId($s->turn_id), 'result_hash' => $hash,
        ]);
        switch ($event->type) {
            case 'turn_admitted':
                if ($phase !== 'queued' || ($e['policy_hash'] ?? null) !== $policy->policy_hash
                    || !is_int($e['history_cursor'] ?? null)) {
                    throw $reject();
                }
                $s->history_cursor = $e['history_cursor'];
                $s->phase = new RunPhase('running', ['step' => 0]);
                break;
            case 'lease_acquired':
                if (!is_int($e['epoch'])) {
                    throw $reject();
                }
                $s->epoch = $e['epoch'];
                if ($s->active_attempt?->state === 'fenced' && $a['epoch'] < $s->epoch) {
                    $intent = self::recover($s, 'LeaseLost', $policy, $attemptNo, $queryable);
                }
                break;
            case 'context_compiled':
                $step = self::running($s);
                self::idle($s);
                if ($step >= $policy->max_steps) {
                    throw $reject();
                }
                $s->guards_passed = [];
                if ($policy->requires_budget && !$s->budget_reserved) {
                    $intent = new Intent('reserve_budget');
                    break;
                }
                $id = self::deriveAttemptId($s->turn_id, $step, 0);
                $s->active_attempt = new AttemptState('fenced', [
                    'attempt_id' => $id, 'epoch' => $s->epoch, 'kind' => AttemptKind::Model->value,
                    'idem_class' => IdempotencyClass::ReadOnly->value, 'idem_key' => $id, 'request_hash' => $e['context_hash'],
                ]);
                $intent = new Intent('dispatch', ['attempt_id' => $id]);
                break;
            case 'budget_reserved':
                if (($s->phase->data['reason'] ?? null) === 'budget') {
                    $s->phase = new RunPhase('running', ['step' => 0]);
                }
                self::running($s);
                $s->budget_reserved = true;
                break;
            case 'budget_denied':
                self::running($s);
                self::idle($s);
                $s->budget_reserved = false;
                $s->phase = new RunPhase('suspended', ['reason' => 'budget']);
                $intent = new Intent('emit_status', ['code' => $e['code']]);
                break;
            case 'effect_settled':
            case 'effect_outcome_unknown':
                if ($s->active_attempt?->state !== 'fenced' || $a['attempt_id'] !== $e['attempt_id'] || $a['epoch'] !== $e['epoch']) {
                    throw $reject('active_attempt_conflict');
                }
                if ($event->type === 'effect_outcome_unknown') {
                    if (!is_string($e['cause'] ?? null)) {
                        throw $reject();
                    }
                    $intent = self::recover($s, $e['cause'], $policy, $attemptNo, $queryable);
                    break;
                }
                $outcome = $e['outcome'];
                if (!is_array($outcome)) {
                    throw $reject();
                }
                $s->active_attempt = new AttemptState('settled', ['attempt_id' => $e['attempt_id'], 'outcome' => $outcome]);
                if ($outcome['status'] === 'failed') {
                    $s->phase = new RunPhase('terminal', ['outcome' => 'failed', 'code' => $outcome['code']]);
                } elseif (!is_string($outcome['receipt_hash'] ?? null)) {
                    throw $reject();
                } elseif ($phase === 'publishing') {
                    $s->phase = $completed($outcome['receipt_hash']);
                } else {
                    $s->phase = new RunPhase('running', ['step' => self::running($s) + 1]);
                    $s->guards_passed = [];
                    if ($policy->required_guards === []) {
                        $intent = self::publish($s, $policy);
                    }
                }
                break;
            case 'query_resolved':
                if ($s->active_attempt?->state !== 'unknown' || $a['attempt_id'] !== $e['attempt_id']) {
                    throw $reject('active_attempt_conflict');
                }
                $outcome = $e['outcome'];
                if (!is_array($outcome)) {
                    throw $reject();
                }
                $s->active_attempt = new AttemptState('reconciled', ['attempt_id' => $e['attempt_id'], 'outcome' => $outcome]);
                if ($phase === 'publishing' && $outcome['status'] === 'found') {
                    if (!is_string($outcome['receipt_hash'] ?? null)) {
                        throw $reject();
                    }
                    $s->phase = $completed($outcome['receipt_hash']);
                } elseif ($phase === 'publishing') {
                    $s->phase = new RunPhase('suspended', ['reason' => 'reconciliation', 'attempt_id' => $e['attempt_id']]);
                } elseif (($s->phase->data['reason'] ?? null) === 'reconciliation') {
                    $s->phase = new RunPhase('running', ['step' => 0]);
                }
                break;
            case 'guard_evaluated':
                self::running($s);
                self::idle($s);
                if (!is_string($e['guard']) || !in_array($e['guard'], $policy->required_guards, true)) {
                    throw $reject('required_guard_missing');
                }
                if ($e['passed']) {
                    if (!in_array($e['guard'], $s->guards_passed, true)) {
                        $s->guards_passed[] = $e['guard'];
                    }
                    $intent = self::publish($s, $policy);
                } else {
                    $s->guards_passed = array_values(array_diff($s->guards_passed, [$e['guard']]));
                }
                break;
            case 'approval_decided':
                if ($phase !== 'suspended' || ($s->phase->data['reason'] ?? null) !== 'approval'
                    || $s->phase->data['proposal_id'] !== $e['proposal_id']) {
                    throw $reject();
                }
                if ($grantVersion === null || $grantVersion !== $e['grant_version']) {
                    throw $reject('grant_version_mismatch');
                }
                $s->phase = match ($e['decision']) {
                    'approve' => new RunPhase('running', ['step' => 0]),
                    'reject', 'revoke' => new RunPhase('terminal', ['outcome' => 'cancelled', 'reason' => $e['decision']]),
                    default => throw $reject(),
                };
                break;
            case 'cancel_requested':
                self::idle($s);
                $s->phase = new RunPhase('terminal', ['outcome' => 'cancelled', 'reason' => $e['reason']]);
                break;
            case 'tick':
                if ($e['now_ms'] > $nowMs) {
                    $intent = new Intent('schedule_wake', ['at_ms' => $e['now_ms']]);
                }
                break;
        }
        return new Decision($state->version, $s, $intent === null ? [] : [$intent], $s->policy_hash);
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
            if ($a['kind'] === AttemptKind::Model->value && $policy->requires_budget) {
                $s->budget_reserved = false;
                return new Intent('reserve_budget');
            }
            if ($attemptNo >= 4294967295) {
                throw new DecisionError('active_attempt_conflict', $s->phase->phase);
            }
            return new Intent('dispatch', ['attempt_id' => self::deriveAttemptId($s->turn_id, self::running($s), $attemptNo + 1)]);
        }
        if ($class === IdempotencyClass::Keyed && $a['idem_key'] !== '') {
            return new Intent('dispatch', ['attempt_id' => $id]);
        }
        if ($queryable) {
            return new Intent('query', ['attempt_id' => $id]);
        }
        $s->phase = new RunPhase('suspended', ['reason' => 'reconciliation', 'attempt_id' => $id]);
        return null;
    }
}

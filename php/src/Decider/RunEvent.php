<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class RunEvent implements \JsonSerializable
{
    private const array TAGS = [
        'turn_admitted',
        'lease_acquired',
        'context_compiled',
        'budget_reserved',
        'budget_denied',
        'effect_settled',
        'effect_outcome_unknown',
        'query_resolved',
        'guard_evaluated',
        'approval_decided',
        'cancel_requested',
        'tick',
    ];

    /** @param array<string, mixed> $data */
    public function __construct(public string $type, public array $data = [])
    {
        if (!in_array($type, self::TAGS, true) || array_key_exists('type', $data)) {
            throw new \InvalidArgumentException('Invalid RunEvent');
        }
        if ($type === 'guard_evaluated' && (!is_bool($data['passed'] ?? null) || !is_string($data['guard'] ?? null))) {
            throw new \InvalidArgumentException('Invalid guard evaluation');
        }
        if (in_array($type, ['lease_acquired', 'effect_settled', 'effect_outcome_unknown'], true)
            && (!is_int($data['epoch'] ?? null) || $data['epoch'] < 0)) {
            throw new \InvalidArgumentException('Invalid epoch');
        }
        $outcome = $data['outcome'] ?? null;
        $status = is_array($outcome) ? ($outcome['status'] ?? null) : null;
        if ($type === 'effect_settled' && !in_array($status, ['succeeded', 'failed'], true)) {
            throw new \InvalidArgumentException('Invalid attempt outcome');
        }
        if ($type === 'query_resolved' && !in_array($status, ['found', 'not_found'], true)) {
            throw new \InvalidArgumentException('Invalid reconciliation outcome');
        }
    }

    /** @return array<string, mixed> */
    public function jsonSerialize(): array
    {
        return ['type' => $this->type] + $this->data;
    }
}

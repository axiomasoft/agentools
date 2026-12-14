<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class Intent implements \JsonSerializable
{
    private const array TAGS = [
        'dispatch',
        'query',
        'reserve_budget',
        'request_approval',
        'publish',
        'schedule_wake',
        'emit_status',
    ];

    /** @param array<string, mixed> $data */
    public function __construct(public string $intent, public array $data = [])
    {
        if (!in_array($intent, self::TAGS, true) || array_key_exists('intent', $data)) {
            throw new \InvalidArgumentException('Invalid Intent');
        }
    }

    /** @return array<string, mixed> */
    public function jsonSerialize(): array
    {
        return ['intent' => $this->intent] + $this->data;
    }
}

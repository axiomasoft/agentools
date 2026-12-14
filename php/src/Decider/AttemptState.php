<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class AttemptState implements \JsonSerializable
{
    private const array TAGS = [
        'fenced',
        'settled',
        'unknown',
        'reconciled',
    ];

    /** @param array<string, mixed> $data */
    public function __construct(public string $state, public array $data = [])
    {
        if (!in_array($state, self::TAGS, true) || array_key_exists('state', $data)) {
            throw new \InvalidArgumentException('Invalid AttemptState');
        }
    }

    /** @return array<string, mixed> */
    public function jsonSerialize(): array
    {
        return ['state' => $this->state] + $this->data;
    }
}

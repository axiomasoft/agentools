<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class RunPhase implements \JsonSerializable
{
    private const array TAGS = [
        'queued',
        'running',
        'suspended',
        'publishing',
        'terminal',
    ];

    /** @param array<string, mixed> $data */
    public function __construct(public string $phase, public array $data = [])
    {
        if (!in_array($phase, self::TAGS, true) || array_key_exists('phase', $data)) {
            throw new \InvalidArgumentException('Invalid RunPhase');
        }
    }

    /** @return array<string, mixed> */
    public function jsonSerialize(): array
    {
        return ['phase' => $this->phase] + $this->data;
    }
}

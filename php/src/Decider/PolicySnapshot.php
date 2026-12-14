<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class PolicySnapshot
{
    public function __construct(
        public string $policy_hash,
        public array $required_guards,
        public int $max_steps,
        public bool $requires_budget,
    ) {}
}

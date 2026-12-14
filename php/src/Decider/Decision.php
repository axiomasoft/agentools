<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final readonly class Decision
{
    /** @param list<Intent> $intents */
    public function __construct(
        public int $expected_version,
        public RunState $next_state,
        public array $intents,
        public string $policy_hash,
    ) {}
}

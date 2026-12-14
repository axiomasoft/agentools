<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final class RunState
{
    /** @param list<string> $guards_passed */
    public function __construct(
        public string $turn_id,
        public RunPhase $phase,
        public int $version,
        public int $epoch,
        public string $policy_hash,
        public int $history_cursor,
        public bool $budget_reserved,
        public ?AttemptState $active_attempt,
        public array $guards_passed,
    ) {}
}

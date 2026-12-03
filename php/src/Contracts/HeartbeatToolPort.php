<?php

declare(strict_types=1);

namespace AgenTools\Contracts;

use AgenTools\Error\ToolExecutionResult;

/** A synchronous tool that can renew its lease between bounded units of work. */
interface HeartbeatToolPort extends ToolPort
{
    /**
     * @param array<string, mixed> $arguments
     * @param \Closure(): void $heartbeat Renew before expiry. Propagate failure and stop work.
     */
    public function callWithHeartbeat(string $tool, array $arguments, string $idempotencyKey, \Closure $heartbeat): ToolExecutionResult;
}

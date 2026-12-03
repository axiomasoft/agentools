<?php

declare(strict_types=1);

namespace AgenTools\Tests\Idempotency;

use AgenTools\Contracts\HeartbeatToolPort;
use AgenTools\Error\ToolExecutionResult;

final class LocalReceiptTool implements HeartbeatToolPort
{
    /** @var array<string, int> Downstream receipts keyed by durable request ID. */
    public array $receipts = [];
    public int $calls = 0;

    public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
    {
        return $this->callWithHeartbeat($tool, $arguments, $idempotencyKey, static function (): void {});
    }

    public function callWithHeartbeat(string $tool, array $arguments, string $idempotencyKey, \Closure $heartbeat): ToolExecutionResult
    {
        ++$this->calls;
        if (\Fiber::getCurrent() !== null) {
            \Fiber::suspend();
            $heartbeat();
        }
        $this->receipts[$idempotencyKey] ??= count($this->receipts) + 1;
        if (\Fiber::getCurrent() !== null) {
            \Fiber::suspend();
            $heartbeat();
        }
        return ToolExecutionResult::success(['receipt' => $this->receipts[$idempotencyKey]]);
    }
}

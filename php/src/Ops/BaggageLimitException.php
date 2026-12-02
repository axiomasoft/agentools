<?php

declare(strict_types=1);

namespace AgenTools\Ops;

use AgenTools\Error\ToolExecutionResult;

final class BaggageLimitException extends \RuntimeException
{
    public function __construct(public readonly ToolExecutionResult $result)
    {
        parent::__construct('Baggage limit exceeded.');
    }
}

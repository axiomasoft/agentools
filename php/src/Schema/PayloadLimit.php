<?php

declare(strict_types=1);

namespace AgenTools\Schema;

use AgenTools\Error\ToolError;
use AgenTools\Error\ToolErrorCode;
use AgenTools\Error\ToolExecutionException;

/** Inclusive UTF-8 byte limits for protocol payloads. */
enum PayloadLimit: string
{
    case Arguments = 'tool.max_arguments_bytes';
    case Result = 'tool.max_result_bytes';
    case Event = 'event_store.max_event_bytes';
    case AuditText = 'audit.max_field_bytes';

    public function maximum(): int
    {
        return match ($this) {
            self::Arguments => 262144,
            self::Result => 1048576,
            self::Event => 2097152,
            self::AuditText => 1024,
        };
    }

    public function assertFits(string $utf8): void
    {
        $size = strlen($utf8);
        if ($size > $this->maximum()) {
            throw new ToolExecutionException(new ToolError(
                ToolErrorCode::LimitExceeded->value,
                'budget',
                false,
                'The payload exceeds its byte limit.',
                context: ['limit_name' => $this->value, 'limit_value' => $this->maximum(), 'observed' => $size],
            ));
        }
    }
}

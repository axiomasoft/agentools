<?php

declare(strict_types=1);

namespace AgenTools\Schema;

use AgenTools\Error\ErrorCategory;
use AgenTools\Error\ToolError;
use AgenTools\Error\ToolErrorCode;

final class CanonicalizationException extends \InvalidArgumentException
{
    public readonly ToolError $error;

    public function __construct(string $message = '', int $code = 0, ?\Throwable $previous = null)
    {
        $this->error = new ToolError(
            ToolErrorCode::CanonicalizationFailed->value,
            ErrorCategory::VALIDATION,
            false,
            'Canonicalization failed.',
            $message !== '' ? $message : null,
        );
        parent::__construct($message, $code, $previous);
    }
}

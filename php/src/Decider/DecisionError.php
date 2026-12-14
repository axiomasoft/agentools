<?php

declare(strict_types=1);

namespace AgenTools\Decider;

final class DecisionError extends \DomainException
{
    public function __construct(
        public readonly string $errorCode,
        public readonly string $phase,
        string $message = '',
    ) {
        parent::__construct($message !== '' ? $message : "{$errorCode} in {$phase}");
    }
}

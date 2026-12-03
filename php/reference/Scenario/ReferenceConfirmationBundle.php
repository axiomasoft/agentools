<?php

declare(strict_types=1);

namespace AgenTools\Reference\Scenario;

use AgenTools\Confirmation\ConfirmationProtocol;
use AgenTools\Confirmation\ConfirmationService;

final readonly class ReferenceConfirmationBundle
{
    public function __construct(
        public ConfirmationService $service,
        public ConfirmationProtocol $protocol,
    ) {
    }
}

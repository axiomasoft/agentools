<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\ConfirmationProtocol;
use AgenTools\Confirmation\ConfirmationService;

/** Trusted confirmation ports for the reference slice (test/reference contour only). */
final readonly class SliceConfirmationBundle
{
    public function __construct(
        public ConfirmationService $service,
        public ConfirmationProtocol $protocol,
    ) {
    }
}

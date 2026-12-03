<?php

declare(strict_types=1);

namespace AgenTools\Reference\Cli;

use AgenTools\Reference\Adapters\DeliveryCollector;
use AgenTools\Reference\Scenario\SliceToolCoordinator;

final readonly class CoordinatorBundle
{
    public function __construct(
        public SliceToolCoordinator $coordinator,
        public DeliveryCollector $collector,
    ) {
    }
}

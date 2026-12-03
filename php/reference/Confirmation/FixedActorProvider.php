<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Contracts\AuthenticatedActorProvider;

final class FixedActorProvider implements AuthenticatedActorProvider
{
    public function __construct(private readonly AuthenticatedActor $actor)
    {
    }

    public function currentActor(): AuthenticatedActor
    {
        return $this->actor;
    }
}

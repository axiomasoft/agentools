<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Confirmation\AuthorizationContext;
use AgenTools\Contracts\AuthorizationContextResolver;

final class FixedAuthorizationContext implements AuthorizationContextResolver
{
    public function __construct(private readonly string $tenantId, private readonly string $resourceId)
    {
    }

    public function resolveContext(AuthenticatedActor $actor, string $actionId, string $toolName): AuthorizationContext
    {
        return new AuthorizationContext($this->tenantId, $this->resourceId);
    }
}

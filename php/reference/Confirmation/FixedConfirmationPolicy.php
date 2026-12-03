<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\ApprovalRequirement;
use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Confirmation\AuthorizationContext;
use AgenTools\Confirmation\ResolvedPolicy;
use AgenTools\Contracts\ConfirmationPolicyResolver;

final class FixedConfirmationPolicy implements ConfirmationPolicyResolver
{
    public function __construct(private readonly string $commitPrincipal)
    {
    }

    public function resolvePolicy(
        AuthenticatedActor $actor,
        AuthorizationContext $context,
        string $actionId,
        string $toolName,
    ): ResolvedPolicy {
        return new ResolvedPolicy(
            policyId: 'reference-slice',
            revision: '1',
            commitPrincipal: $this->commitPrincipal,
            approvalRequirement: ApprovalRequirement::none(),
            validUntil: new \DateTimeImmutable('+1 day'),
        );
    }
}

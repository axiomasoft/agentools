<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\AuthorizationDecision;
use AgenTools\Confirmation\AuthorizationRequest;
use AgenTools\Contracts\ConfirmationAuthorizer;

final class AllowConfirmationAuthorizer implements ConfirmationAuthorizer
{
    public function authorize(AuthorizationRequest $request): AuthorizationDecision
    {
        return AuthorizationDecision::allow();
    }
}

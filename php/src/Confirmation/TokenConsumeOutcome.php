<?php

declare(strict_types=1);

namespace AgenTools\Confirmation;

use AgenTools\Error\ToolErrorCode;

/**
 * Final outcome recorded for a presented confirmation token (the `outcome` column of
 * `confirmation_consumed_tokens`). A token stays `presented` unless a refinement applies.
 */
enum TokenConsumeOutcome: string
{
    case Presented = 'presented';
    case Authorized = 'authorized';
    case AuthorizationDenied = 'authorization_denied';
    case PolicyDenied = 'policy_denied';

    /** Outcome that a commit refusal refines the token to, or null when it stays presented. */
    public static function forFailure(ConfirmationFailure $failure): ?self
    {
        return match (ToolErrorCode::tryFrom($failure->error->code)) {
            ToolErrorCode::ConfirmationPolicyDenied, ToolErrorCode::ConfirmationPolicyChanged => self::PolicyDenied,
            ToolErrorCode::ConfirmationAuthorizationDenied => self::AuthorizationDenied,
            default => null,
        };
    }

    /** Validates a refinement passed through the string-typed store contract. */
    public static function refinement(string $outcome): self
    {
        $refined = self::tryFrom($outcome);
        if ($refined === null || $refined === self::Presented) {
            throw new \InvalidArgumentException('Invalid consume outcome.');
        }
        return $refined;
    }
}

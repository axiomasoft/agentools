<?php

declare(strict_types=1);

namespace AgenTools\Tests\Confirmation;

use AgenTools\Confirmation\ConfirmationFailure;
use AgenTools\Confirmation\TokenConsumeOutcome;
use PHPUnit\Framework\TestCase;

final class TokenConsumeOutcomeTest extends TestCase
{
    public function testOnlyPolicyAndAuthorizationRefusalsRefineThePresentedToken(): void
    {
        self::assertSame(TokenConsumeOutcome::PolicyDenied, TokenConsumeOutcome::forFailure(ConfirmationFailure::policyDenied()));
        self::assertSame(TokenConsumeOutcome::PolicyDenied, TokenConsumeOutcome::forFailure(ConfirmationFailure::policyChanged()));
        self::assertSame(TokenConsumeOutcome::AuthorizationDenied, TokenConsumeOutcome::forFailure(ConfirmationFailure::authorizationDenied()));
        foreach ([
            ConfirmationFailure::principalMismatch(),
            ConfirmationFailure::approvalMissing(),
            ConfirmationFailure::approvalStale(),
            ConfirmationFailure::approvalMismatch(),
            ConfirmationFailure::quorumInsufficient(),
            ConfirmationFailure::separationViolation(),
        ] as $failure) {
            self::assertNull(TokenConsumeOutcome::forFailure($failure), $failure->error->code);
        }
    }

    public function testRefinementRejectsPresentedAndUnknownValues(): void
    {
        self::assertSame(TokenConsumeOutcome::Authorized, TokenConsumeOutcome::refinement('authorized'));
        foreach (['presented', 'approved', ''] as $value) {
            try {
                TokenConsumeOutcome::refinement($value);
                self::fail('Expected rejection of ' . $value);
            } catch (\InvalidArgumentException) {
                self::addToAssertionCount(1);
            }
        }
    }
}

<?php

declare(strict_types=1);

namespace AgenTools\Contracts;

use AgenTools\Confirmation\TokenConsumeOutcome;

interface ConfirmationTokenStore
{
    public function consume(
        string $tenantId,
        string $tokenId,
        string $tokenDigestHex,
        string $purpose,
        \DateTimeImmutable $expiresAt,
        \DateTimeImmutable $now,
    ): void;

    public function refineOutcome(string $tenantId, string $tokenId, TokenConsumeOutcome $outcome): void;

    public function cleanup(\DateTimeImmutable $now, \DateInterval $retention): int;
}

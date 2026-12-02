<?php

declare(strict_types=1);

namespace AgenTools\Tests\Idempotency;

use AgenTools\Idempotency\ArgumentsFingerprint;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class ArgumentsFingerprintGapTest extends TestCase
{
    /** IDE-6, IDE-7, CNF-38; prepare has no token, commit presents one, and both fingerprints must match. */
    public function testConfirmationTokenAndMetaDoNotChangeTheFingerprint(): void
    {
        $canonicalizer = new Canonicalizer();
        self::assertSame(ArgumentsFingerprint::fromJcs('{}')->value, ArgumentsFingerprint::fromArguments([], $canonicalizer)->value);
        $domain = [
            'counterparty_id' => 'cp-3391',
            'amount_minor' => 1450000,
            'purpose' => 'Оплата по счёту',
        ];
        $commit = $domain;
        $commit['confirmation_token'] = 'at1.eyJ2IjoxfQ.Zm9vYmFy';
        $commit['_meta'] = ['dev.agentools/action' => ['idempotency_key' => 'at1:abcdefgh']];

        self::assertSame(
            ArgumentsFingerprint::fromArguments($domain, $canonicalizer)->value,
            ArgumentsFingerprint::fromArguments($commit, $canonicalizer)->value,
        );
    }
}

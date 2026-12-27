<?php

declare(strict_types=1);

namespace AgenTools\Confirmation;

final readonly class VerificationKey
{
    public function __construct(
        public KeyId $id,
        public string $algorithm,
        #[\SensitiveParameter] public string $secret,
        public KeyState $state,
    ) {
        if ($algorithm !== 'HS256') {
            throw new \InvalidArgumentException('Verification keys allow HS256 only.');
        }
        if (strlen($secret) < 32) {
            throw new \InvalidArgumentException('HS256 keys must be at least 32 bytes.');
        }
    }

    /** @return array<string, mixed> */
    public function __debugInfo(): array
    {
        return [
            'id' => $this->id->value,
            'algorithm' => $this->algorithm,
            'secret' => '[redacted]',
            'state' => $this->state->value,
        ];
    }

    public function canVerify(): bool
    {
        return $this->state === KeyState::Active || $this->state === KeyState::VerifyOnly;
    }
}

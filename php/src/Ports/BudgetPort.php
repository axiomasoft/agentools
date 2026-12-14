<?php

declare(strict_types=1);

namespace AgenTools\Ports;

/** Host-owned budget/1 reservations and usage settlement. */
interface BudgetPort
{
    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function reserve(array $request): array;

    /**
     * @param array<string, mixed> $usage
     * @return array<string, mixed>
     */
    public function settle(string $reservationRef, array $usage): array;

    public function release(string $reservationRef, string $reason): void;
}

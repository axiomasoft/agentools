<?php

declare(strict_types=1);

namespace AgenTools\Ports;

/** Host-owned budget/1 reservations and usage settlement. */
interface BudgetPort
{
    public function reserve(array $request): array;

    public function settle(string $reservationRef, array $usage): array;

    public function release(string $reservationRef, string $reason): void;
}

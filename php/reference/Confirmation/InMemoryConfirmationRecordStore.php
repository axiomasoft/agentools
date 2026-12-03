<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\ConfirmationRecord;
use AgenTools\Contracts\ConfirmationRecordStore;

final class InMemoryConfirmationRecordStore implements ConfirmationRecordStore
{
    /** @var array<string, ConfirmationRecord> */
    private array $records = [];

    public function save(ConfirmationRecord $record): void
    {
        $key = $record->tenantId . '|' . $record->proposal->proposalId . '|' . $record->proposal->proposalVersion;
        $this->records[$key] = $record;
    }

    public function load(string $proposalId, int $proposalVersion): ?ConfirmationRecord
    {
        foreach ($this->records as $record) {
            if ($record->proposal->proposalId === $proposalId && $record->proposal->proposalVersion === $proposalVersion) {
                return $record;
            }
        }

        return null;
    }
}

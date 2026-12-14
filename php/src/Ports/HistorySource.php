<?php

declare(strict_types=1);

namespace AgenTools\Ports;

/** Authoritative history/1 source. Unavailability must stop publication. */
interface HistorySource
{
    /** @return array{history_cursor: int, source_revision: string} */
    public function snapshot(string $conversationKey): array;

    /**
     * Read only visible messages through the inclusive cursor in ascending sequence order.
     * Fail if the pinned revision cannot be served. Never substitute a newer snapshot.
     *
     * @return array{history_cursor: int, source_revision: string, messages: list<array{seq: int, role: string, body_ref: string}>}
     */
    public function read(string $conversationKey, int $historyCursor, string $sourceRevision): array;
}

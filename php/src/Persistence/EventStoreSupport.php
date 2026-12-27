<?php

declare(strict_types=1);

namespace AgenTools\Persistence;

use AgenTools\Error\EventStoreFailure;
use AgenTools\Schema\Canonicalizer;
use AgenTools\Schema\PayloadLimit;

/** Shared append/load bounds and classify-before-insert checks for EventStore adapters. */
final class EventStoreSupport
{
    public const DEFAULT_PAGE = 500;
    public const MAX_PAGE = 1000;
    public const MAX_BATCH = 64;

    public function __construct(private readonly Canonicalizer $canonicalizer = new Canonicalizer())
    {
    }

    /** @param list<UncommittedEvent> $events */
    public function assertAppendable(string $tenantId, string $actionId, array $events): void
    {
        if ($tenantId === '' || $actionId === '') {
            throw EventStoreFailure::streamIdentity();
        }
        if ($events === []) {
            throw EventStoreFailure::batchEmpty();
        }
        if (count($events) > self::MAX_BATCH) {
            throw EventStoreFailure::batchLimit(count($events));
        }
        $seen = [];
        foreach ($events as $event) {
            if (isset($seen[$event->eventId])) {
                throw EventStoreFailure::duplicateInBatch($event->eventId);
            }
            $seen[$event->eventId] = true;
            if ($this->isSeqDerived($event->eventId, $actionId)) {
                throw EventStoreFailure::seqDerivedEventId($event->eventId);
            }
            $this->assertAuditPayload($event);
        }
    }

    public function contentHash(string $tenantId, string $actionId, UncommittedEvent $event): string
    {
        $envelope = [
            'action_id' => $actionId,
            'actor' => $event->actor->toArray(),
            'event_id' => $event->eventId,
            'event_version' => $event->eventVersion,
            'kind' => $event->kind,
            'payload' => (object) $event->payload,
            'spec_rev' => $event->specRevision,
            'tenant_id' => $tenantId,
            'ts' => $event->timestamp,
        ];
        if ($event->epoch !== null) {
            $envelope['epoch'] = $event->epoch;
        }

        $canonical = $this->canonicalizer->canonicalize($envelope);
        PayloadLimit::Event->assertFits($canonical);
        return 'sha-256:' . hash('sha256', $canonical);
    }

    /** @return array<string, mixed> */
    public function decodePayload(string $json): array
    {
        $decoded = $this->canonicalizer->decodePreserving($json);
        if ($decoded instanceof \stdClass) {
            $decoded = get_object_vars($decoded);
        }
        if (!is_array($decoded)) {
            throw new \RuntimeException('Stored event payload is not an object.');
        }
        $payload = [];
        foreach ($decoded as $key => $value) {
            if (!is_string($key)) {
                throw new \RuntimeException('Stored event payload is not an object.');
            }
            $payload[$key] = $value;
        }

        return $payload;
    }

    private function isSeqDerived(string $eventId, string $actionId): bool
    {
        return (bool) preg_match('/^ev-.+-\d+$/D', $eventId)
            || str_starts_with($eventId, 'ev-' . $actionId . '-');
    }

    private function assertAuditPayload(UncommittedEvent $event): void
    {
        if (!str_starts_with($event->kind, 'audit.')) {
            return;
        }
        (new \AgenTools\Ops\AuditRedaction())->assertPayload($event->payload, $event->kind);
    }
}

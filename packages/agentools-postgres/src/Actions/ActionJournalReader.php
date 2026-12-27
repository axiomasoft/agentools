<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Postgres\Actions;

use AgenTools\Action\{ActionReducer, FoldedAction, JournalHashChain};
use AgenTools\Persistence\{EventStoreSupport, UncommittedEvent};
use AgenTools\Schema\Canonicalizer;
use AgenToolsPlatform\Core\Common\{ActionId, IntegrityConflict};
use AgenToolsPlatform\Postgres\Runtime\{Connection, RepositoryContext};

/**
 * Shared paged action-journal reader that batch-verifies stored content hashes
 * instead of executing N+1 per-event queries under FOR UPDATE locks.
 */
final readonly class ActionJournalReader
{
    public function __construct(private RepositoryContext $environment)
    {
    }

    public function fold(ActionId $action, string $conflictMessage = 'Journal content hash conflict'): FoldedAction
    {
        $db = $this->environment->db;
        $journal = $db->journal();
        $reducer = new ActionReducer('v1', new JournalHashChain(new Canonicalizer()));
        $state = new FoldedAction();
        $rules = new EventStoreSupport();

        do {
            $page = $journal->load($action->tenant->value, $action->value, $state->seq, 1000);
            if ($page->events === []) {
                break;
            }

            $placeholders = [];
            $params = ['tenant' => $action->tenant->value];
            foreach ($page->events as $index => $event) {
                $param = 'eid_' . $index;
                $placeholders[] = ':' . $param;
                $params[$param] = $event->eventId;
            }

            $statement = $db->execute(
                'SELECT event_id, content_hash FROM ' . $db->table('agentools_events')
                . ' WHERE tenant_id=:tenant AND event_id IN (' . implode(', ', $placeholders) . ')',
                $params,
            );
            /** @var array<string, string> $hashesByEventId */
            $hashesByEventId = [];
            while (($row = $statement->fetch(\PDO::FETCH_ASSOC)) !== false) {
                $hashesByEventId[Connection::text($row, 'event_id')] = Connection::text($row, 'content_hash');
            }

            foreach ($page->events as $event) {
                $storedHash = $hashesByEventId[$event->eventId] ?? null;
                $computedHash = $rules->contentHash(
                    $action->tenant->value,
                    $action->value,
                    new UncommittedEvent(
                        $event->eventId,
                        $event->kind,
                        $event->eventVersion,
                        $event->specRevision,
                        $event->actor,
                        $event->timestamp,
                        $event->payload,
                        $event->epoch,
                    ),
                );
                if ($storedHash === null || !hash_equals($storedHash, $computedHash)) {
                    throw new IntegrityConflict($conflictMessage);
                }
                $state = $reducer->apply($state, $event);
            }
        } while ($page->hasMore);

        return $state;
    }
}

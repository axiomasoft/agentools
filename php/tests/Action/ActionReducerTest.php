<?php

declare(strict_types=1);

namespace AgenTools\Tests\Action;

use AgenTools\Action\ActionEvent;
use AgenTools\Action\ActionJournal;
use AgenTools\Action\ActionReducer;
use AgenTools\Action\FoldedAction;
use AgenTools\Action\ActionSnapshot;
use AgenTools\Action\ActionStatus;
use AgenTools\Action\Actor;
use AgenTools\Action\EventUpcaster;
use AgenTools\Action\EventUpcasterChain;
use AgenTools\Action\EffectRecord;
use AgenTools\Action\JournalHashChain;
use AgenTools\Action\JournalIntegrityException;
use AgenTools\Action\LifecycleException;
use AgenTools\Action\VersionConflict;
use AgenTools\Error\ToolErrorCode;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class ActionReducerTest extends TestCase
{
    public function testItFoldsLifecycleFromJournalOnly(): void
    {
        $journal = new ActionJournal();
        foreach ([
            $this->event(1, 0, 'action_created'),
            $this->event(2, 1, 'epoch_started', [], 1),
            $this->event(3, 2, 'action_started'),
            $this->event(4, 3, 'effect_requested', ['effect_id' => 'payment-1', 'tool_name' => 'payment_send'], 1),
            $this->event(5, 4, 'effect_confirmed', ['effect_id' => 'payment-1', 'external_ref' => 'pay-9'], 1),
            $this->event(6, 5, 'action_completed'),
        ] as $event) {
            $journal = $journal->append($event);
        }

        $state = $journal->state();
        self::assertSame(ActionStatus::Completed, $state->status);
        self::assertSame(6, $state->seq);
        $effect = $state->effects['payment-1'] ?? null;
        self::assertInstanceOf(EffectRecord::class, $effect);
        self::assertSame('pay-9', $effect->externalRef);
        self::assertTrue($state->status->isTerminal());
    }

    public function testItPreservesUnknownEventsWithoutChangingState(): void
    {
        $reducer = new ActionReducer('v1');
        $state = $reducer->fold([
            $this->event(1, 0, 'action_created'),
            $this->event(2, 1, 'vendor.future_event', ['future_member' => ['deep' => true]]),
        ]);

        self::assertSame(ActionStatus::Created, $state->status);
        self::assertSame(2, $state->seq);
        self::assertSame(['future_member' => ['deep' => true]], $this->event(2, 1, 'vendor.future_event', ['future_member' => ['deep' => true]])->toArray()['payload']);
    }

    /** ALC-21; a stale expected_prev_seq is a typed version conflict, not a transition error. */
    public function testGuardOrderReportsVersionConflictBeforeInvalidTransition(): void
    {
        try {
            (new ActionReducer('v1'))->fold([
                $this->event(1, 0, 'action_created'),
                $this->event(2, 0, 'action_completed'),
            ]);
            self::fail('Expected a version conflict.');
        } catch (VersionConflict $exception) {
            self::assertSame(ToolErrorCode::VersionConflict->value, $exception->error->code);
            self::assertSame(['expected_prev_seq' => 0, 'actual_prev_seq' => 1], $exception->error->context);
        }
    }

    /** ALC-31; recorded events are immutable value objects, not mutable envelopes. */
    public function testRecordedEventsCannotBeMutatedInPlace(): void
    {
        $event = $this->event(1, 0, 'action_created');
        $reflection = new \ReflectionClass($event);

        self::assertTrue($reflection->isReadOnly());
        self::assertNotSame($event, $event->withPreviousHash('sha-256:' . str_repeat('a', 64)));
        self::assertNull($event->previousHash);
    }

    /** ALC-3; folding the same journal twice yields a byte-identical projection payload. */
    public function testFoldIsDeterministicAcrossRuns(): void
    {
        $events = [
            $this->event(1, 0, 'action_created'),
            $this->event(2, 1, 'epoch_started', [], 1),
            $this->event(3, 2, 'action_started'),
            $this->event(4, 3, 'input_recorded', ['name' => 'prompt', 'value' => 'hello']),
            $this->event(5, 4, 'action_completed'),
        ];
        $reducer = new ActionReducer('v1');

        $first = $this->serializeFoldedState($reducer->fold($events));
        $second = $this->serializeFoldedState($reducer->fold($events));

        self::assertSame($first, $second);
    }

    public function testItRejectsEventAfterTerminalAction(): void
    {
        $this->expectException(LifecycleException::class);
        (new ActionReducer('v1'))->fold([
            $this->event(1, 0, 'action_created'),
            $this->event(2, 1, 'action_started'),
            $this->event(3, 2, 'action_completed'),
            $this->event(4, 3, 'input_recorded', ['name' => 'now', 'value' => 'later']),
        ]);
    }

    /** ALC-30, ALC-31; the upcast is pure and leaves the recorded event untouched. */
    public function testItUpcastsOnlyWhileReadingTheJournal(): void
    {
        $recorded = $this->event(1, 0, 'action_created');
        $upcaster = new class implements EventUpcaster {
            public function supports(ActionEvent $event): bool
            {
                return $event->kind === 'action_created' && $event->eventVersion === 1;
            }

            public function upcast(ActionEvent $event): ActionEvent
            {
                return new ActionEvent($event->eventId, $event->actionId, $event->seq, $event->expectedPrevSeq, $event->timestamp, $event->actor, $event->kind, 2, $event->specRevision, $event->payload, $event->epoch, $event->previousHash);
            }
        };

        $state = (new ActionReducer(specRevision: 'v1', upcasters: new EventUpcasterChain([$upcaster])))->fold([$recorded]);

        self::assertSame(ActionStatus::Created, $state->status);
        self::assertSame(1, $recorded->eventVersion);
    }

    /** ALC-35, ALC-36, ALC-37; a changed record breaks the separate integrity failure. */
    public function testItRejectsATamperedHashChain(): void
    {
        $chain = new JournalHashChain(new Canonicalizer());
        $reducer = new ActionReducer(specRevision: 'v1', hashChain: $chain);
        $first = $this->event(1, 0, 'action_created');
        self::assertStringContainsString('"payload":{}', (new Canonicalizer())->canonicalize($first->hashInput()));
        $state = $reducer->fold([$first]);
        $second = $this->event(2, 1, 'action_started')->withPreviousHash($state->previousHash);
        self::assertSame(ActionStatus::Running, $reducer->fold([$first, $second])->status);

        $this->expectException(JournalIntegrityException::class);
        $reducer->fold([$first, $this->event(2, 1, 'action_started')->withPreviousHash('sha-256:' . str_repeat('0', 64))]);
    }

    /** ALC-32, ALC-33; projection plus journal tail restores the same folded state. */
    public function testItRestoresFromSnapshotAndJournalTail(): void
    {
        $reducer = new ActionReducer('v1');
        $firstTwo = [$this->event(1, 0, 'action_created'), $this->event(2, 1, 'action_started')];
        $snapshot = new ActionSnapshot($reducer->fold($firstTwo), 'v1');
        $tail = [$this->event(3, 2, 'action_completed')];

        self::assertSame(
            $reducer->fold([...$firstTwo, ...$tail])->status,
            ActionJournal::restore($snapshot, $tail, $reducer)->status,
        );
    }

    private function serializeFoldedState(FoldedAction $state): string
    {
        $effects = [];
        foreach ($state->effects as $effectId => $effect) {
            $effects[$effectId] = [
                'effect_id' => $effect->effectId,
                'status' => $effect->status->value,
                'epoch' => $effect->epoch,
                'requested_seq' => $effect->requestedSeq,
                'tool_name' => $effect->toolName,
                'idempotency_key' => $effect->idempotencyKey,
                'external_ref' => $effect->externalRef,
            ];
        }
        ksort($effects);

        return json_encode([
            'action_id' => $state->actionId,
            'status' => $state->status?->value,
            'seq' => $state->seq,
            'epoch' => $state->epoch,
            'inputs' => $state->inputs,
            'effects' => $effects,
            'cancellation_requested' => $state->cancellationRequested,
            'previous_hash' => $state->previousHash,
        ], JSON_THROW_ON_ERROR);
    }

    /** @param array<string, mixed> $payload */
    private function event(int $seq, int $previous, string $kind, array $payload = [], ?int $epoch = null): ActionEvent
    {
        return new ActionEvent(
            "event-{$seq}",
            'action-1',
            $seq,
            $previous,
            '2026-08-03T09:14:22.118Z',
            new Actor('system', 'worker-1'),
            $kind,
            1,
            'v1',
            $payload,
            $epoch,
        );
    }
}

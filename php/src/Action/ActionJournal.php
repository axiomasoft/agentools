<?php

declare(strict_types=1);

namespace AgenTools\Action;

/** Append-only action journal. Its state is always derived by ActionReducer. */
final readonly class ActionJournal
{
    /** @param list<ActionEvent> $events */
    public function __construct(private array $events = [])
    {
    }

    /** @return list<ActionEvent> */
    public function events(): array
    {
        return $this->events;
    }

    public function append(ActionEvent $event, ?ActionReducer $reducer = null): self
    {
        $events = [...$this->events, $event];
        self::fold($events, $reducer);

        return new self($events);
    }

    public function state(?ActionReducer $reducer = null): FoldedAction
    {
        return self::fold($this->events, $reducer);
    }

    /** @param list<ActionEvent> $tail */
    public static function restore(ActionSnapshot $snapshot, array $tail, ?ActionReducer $reducer = null): FoldedAction
    {
        self::assertSupportedRevision($snapshot->specRevision);
        $reducer ??= new ActionReducer('v1');
        $state = $snapshot->state;
        foreach ($tail as $event) {
            self::assertSupportedRevision($event->specRevision);
            $state = $reducer->apply($state, $event);
        }

        return $state;
    }

    /** @param list<ActionEvent> $events */
    private static function fold(array $events, ?ActionReducer $reducer): FoldedAction
    {
        foreach ($events as $event) {
            self::assertSupportedRevision($event->specRevision);
        }

        return ($reducer ?? new ActionReducer('v1'))->fold($events);
    }

    private static function assertSupportedRevision(string $specRevision): void
    {
        if (!in_array($specRevision, ['v1'], true)) {
            throw new \InvalidArgumentException('An action journal must declare a supported specification revision.');
        }
    }
}

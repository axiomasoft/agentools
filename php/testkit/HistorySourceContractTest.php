<?php

declare(strict_types=1);

namespace AgenTools\TestKit;

use AgenTools\Ports\HistorySource;
use PHPUnit\Framework\TestCase;

/**
 * Map AgenTools\TestKit\ to php/testkit/ in the adapter's test autoloader.
 * Each test starts with an empty conversation. Append through the adapter's
 * fixture API so reads exercise the real visibility and revision rules.
 */
abstract class HistorySourceContractTest extends TestCase
{
    abstract protected function source(): HistorySource;

    abstract protected function conversationKey(): string;

    /** Return the sequence assigned to this fixture message. */
    abstract protected function appendMessage(string $bodyRef, string $visibility): int;

    final public function testHistoryOmitsHiddenMessagesAndIncludesTheCursor(): void
    {
        $first = $this->appendMessage('first', 'visible');
        $this->appendMessage('secret', 'hidden');
        $last = $this->appendMessage('last', 'visible');
        $source = $this->source();
        $key = $this->conversationKey();
        $snapshot = $source->snapshot($key);
        self::assertSame($last, $snapshot['history_cursor']);

        $page = $source->read($key, $snapshot['history_cursor'], $snapshot['source_revision']);
        self::assertSame([$first, $last], array_column($page['messages'], 'seq'));
        self::assertSame(['first', 'last'], array_column($page['messages'], 'body_ref'));
    }

    final public function testPinnedHistoryIsDeterministicAcrossLaterAppends(): void
    {
        $cursor = $this->appendMessage('before', 'visible');
        $source = $this->source();
        $key = $this->conversationKey();
        $snapshot = $source->snapshot($key);
        self::assertSame($cursor, $snapshot['history_cursor']);
        self::assertSame($snapshot, $source->snapshot($key));
        $revision = $snapshot['source_revision'];
        self::assertIsString($revision);
        self::assertNotSame('', $revision);

        $before = $source->read($key, $cursor, $revision);
        self::assertSame(['before'], array_column($before['messages'], 'body_ref'));
        $later = $this->appendMessage('after', 'visible');
        self::assertGreaterThan($cursor, $later);
        self::assertSame($later, $source->snapshot($key)['history_cursor']);

        $replay = $source->read($key, $cursor, $revision);
        self::assertSame($cursor, $replay['history_cursor']);
        self::assertSame($revision, $replay['source_revision']);
        self::assertSame($before, $replay);
    }
}

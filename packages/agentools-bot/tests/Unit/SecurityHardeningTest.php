<?php

declare(strict_types=1);

namespace AgenTools\Bot\Tests\Unit;

use AgenTools\Bot\BotCompiler;
use AgenTools\Bot\BotRunner;
use AgenTools\Bot\BotSpec;
use AgenTools\Bot\Http\EndpointSecurityPolicy;
use AgenTools\Bot\Http\HttpTransportInterface;
use AgenTools\Bot\LoqumVoiceClient;
use AgenTools\Bot\ScriptedModel;
use AgenTools\Bot\SqliteBotStore;
use AgenTools\Bot\ThinHttpSseModelPort;
use DomainException;
use InvalidArgumentException;
use PHPUnit\Framework\TestCase;
use RuntimeException;

final class SecurityHardeningTest extends TestCase
{
    public function testEndpointPolicyRejectsInsecureAndSsrfTargets(): void
    {
        $strict = new EndpointSecurityPolicy();
        $loopback = new EndpointSecurityPolicy(allowInsecureLoopback: true);

        foreach ([
            'http://example.com',
            'http://127.0.0.1:8080',
            'https://user:pass@example.com',
            'https://169.254.169.254/latest/meta-data',
            'https://10.0.0.5',
            'https://example.com?foo=bar',
            'https://example.com#frag',
            "https://example.com\r\nX-Injected: 1",
            'ftp://example.com',
        ] as $bad) {
            try {
                $strict->validateOrigin($bad);
                self::fail("Expected strict policy to reject {$bad}");
            } catch (InvalidArgumentException) {
                $this->addToAssertionCount(1);
            }
        }

        self::assertSame('http://127.0.0.1:8080', $loopback->validateOrigin('http://127.0.0.1:8080')['origin']);
        $this->expectException(InvalidArgumentException::class);
        $loopback->validateOrigin('http://example.com');
    }

    public function testLoqumClientRejectsCrlfJwtAndTruncatesErrorBodies(): void
    {
        try {
            new LoqumVoiceClient('https://voice.example.com', "tok\r\nX-Evil: 1");
            self::fail('Expected CRLF JWT to be rejected');
        } catch (InvalidArgumentException) {
            $this->addToAssertionCount(1);
        }

        $client = new LoqumVoiceClient('https://voice.example.com', 'secret-jwt-value');
        self::assertStringNotContainsString('secret-jwt-value', print_r($client, true));

        $fakeTransport = new class implements HttpTransportInterface {
            public function send(string $method, string $url, array $headers, ?string $body, int $timeoutMs, int $maxBytes): array
            {
                return ['status' => 500, 'body' => str_repeat('E', 1000)];
            }
        };
        $failing = new LoqumVoiceClient('https://voice.example.com', 'jwt', transport: $fakeTransport);
        try {
            $failing->capabilities();
            self::fail('Expected 500 error');
        } catch (RuntimeException $e) {
            self::assertLessThan(320, strlen($e->getMessage()));
        }

        $this->expectException(InvalidArgumentException::class);
        new ThinHttpSseModelPort('http://example.com/sse');
    }

    public function testSqliteLeaseTimestampsNormalizeSpaceVsTAndHistorySourceWorks(): void
    {
        $store = SqliteBotStore::open(':memory:');
        $conv = $store->findOrCreateConversation('c1', 'local', 'demo', 1, 'p1');
        self::assertSame('demo', $conv['bot_id']);
        // Idempotent second call must return existing conversation without throwing PK error.
        $again = $store->findOrCreateConversation('c1', 'local', 'demo', 1, 'p1');
        self::assertSame('demo', $again['bot_id']);

        $turnId = $store->admitTurnLocal('c1', 't1', 'hello', 'p1', 'turn-1', 'dlv-1');
        $snap = $store->snapshot('c1');
        $history = $store->read('c1', $snap['history_cursor'], $snap['source_revision']);
        self::assertCount(1, $history['messages']);
        self::assertSame('hello', $history['messages'][0]['body_ref']);

        // Store lease_until with legacy space separator later than T-separated now.
        $turn = $store->acquireLease($turnId, '2026-12-26 10:00:00', '2026-12-26 12:00:00');
        self::assertSame(2, $turn['epoch']);
        try {
            $store->acquireLease($turnId, '2026-12-26T11:00:00Z', '2026-12-26T13:00:00Z');
            self::fail('Space-vs-T lease comparison must not allow premature takeover');
        } catch (DomainException $e) {
            self::assertSame('LeaseBusy', $e->getMessage());
        }

        try {
            $store->read('c1', $snap['history_cursor'], 'local:c1:999');
            self::fail('Mismatched source_revision must be rejected');
        } catch (DomainException) {
            $this->addToAssertionCount(1);
        }
    }

    public function testBotRunnerSettlesToolAttemptFailedWhenToolThrows(): void
    {
        $spec = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json');
        $compiled = BotCompiler::compile(
            $spec,
            ['example.lookup' => static fn (string $_): mixed => throw new RuntimeException('boom')],
            ['demo.fixed' => new ScriptedModel()],
        );
        $store = SqliteBotStore::open(':memory:');
        $runner = new BotRunner($compiled, $store);

        try {
            $runner->run('conv-1', 'trig-1', 'hello');
            self::fail('Expected tool exception');
        } catch (RuntimeException $e) {
            self::assertSame('boom', $e->getMessage());
        }

        $attemptStmt = $store->pdo()->query("SELECT state, error_code FROM agt_attempts WHERE kind = 'tool'");
        self::assertNotFalse($attemptStmt);
        $attemptState = $attemptStmt->fetch();
        self::assertIsArray($attemptState);
        self::assertSame('failed', $attemptState['state']);
        self::assertSame('tool_exception', $attemptState['error_code']);

        $turnStmt = $store->pdo()->query('SELECT state FROM agt_turns LIMIT 1');
        self::assertNotFalse($turnStmt);
        $turnState = $turnStmt->fetchColumn();
        self::assertSame('failed', $turnState);
    }

    public function testBotSpecFromFileRejectsOversizeFile(): void
    {
        $tmp = tempnam(sys_get_temp_dir(), 'agt_spec_');
        self::assertIsString($tmp);
        try {
            file_put_contents($tmp, str_repeat(' ', 1024 * 1024 + 10));
            $this->expectException(InvalidArgumentException::class);
            BotSpec::fromFile($tmp);
        } finally {
            @unlink($tmp);
        }
    }
}

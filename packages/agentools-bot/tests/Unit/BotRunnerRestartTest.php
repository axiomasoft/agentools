<?php

declare(strict_types=1);

namespace AgenTools\Bot\Tests\Unit;

use AgenTools\Bot\BotCompiler;
use AgenTools\Bot\BotRunner;
use AgenTools\Bot\BotSpec;
use AgenTools\Bot\ScriptedModel;
use AgenTools\Bot\SqliteBotStore;
use AgenTools\Bot\ThinHttpSseModelPort;
use AgenTools\Ports\HistorySource;
use AgenTools\Ports\ModelPort;
use DomainException;
use PHPUnit\Framework\TestCase;
use RuntimeException;

if (!class_exists(BotSpec::class, false)) {
    spl_autoload_register(static function (string $class): void {
        if (str_starts_with($class, 'AgenTools\\Bot\\')) {
            $path = dirname(__DIR__, 2) . '/src/' . str_replace('\\', '/', substr($class, 14)) . '.php';
            if (is_file($path)) {
                require_once $path;
            }
        }
    });
}

final class BotRunnerRestartTest extends TestCase
{
    /** @var list<string> */
    private array $tempDirs = [];

    protected function tearDown(): void
    {
        foreach ($this->tempDirs as $dir) {
            $this->removeTree($dir);
        }
        $this->tempDirs = [];
    }

    public function testRestartReplayInspectAndBodyConflict(): void
    {
        $dir = $this->tempDir();
        $db = $dir . '/bot.sqlite';

        $first = $this->runCli([$db, 'M1', 'compare'], 'run');
        self::assertSame(0, $first['exit'], $first['stderr']);

        $reply = json_decode($first['stdout'], true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($reply);
        self::assertTrue($reply['is_scripted']);
        self::assertIsArray($reply['outcome'] ?? null);
        self::assertIsArray($reply['outcome']['parts'] ?? null);
        self::assertIsArray($reply['outcome']['parts'][1] ?? null);
        self::assertSame('A7:2', $reply['outcome']['parts'][1]['ref']);

        foreach ([['run', ['compare']], ['replay', ['compare']], ['inspect', []]] as [$op, $extra]) {
            $res = $this->runCli(array_merge([$db, 'M1'], $extra), $op);
            self::assertSame(0, $res['exit'], $res['stderr']);
            self::assertSame($first['stdout'], $res['stdout']);
        }

        // Reopen with a brand-new SqliteBotStore and spying ModelPort: replay must NOT invoke model.
        $spy = new class implements ModelPort {
            public int $calls = 0;

            public function invokeOnce(array $request): array
            {
                ++$this->calls;
                return [
                    'status' => 'completed',
                    'parts' => [['type' => 'text', 'text' => 'unexpected']],
                    'finish_reason' => 'stop',
                    'provider_ref' => 'spy',
                    'usage' => null,
                ];
            }
        };
        $spec = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json');
        $compiled = BotCompiler::compile(
            $spec,
            ['example.lookup' => static fn (string $_b): array => ['ref' => 'A7:2', 'text' => 'Compare 1/2 and 1/3 using sixths.']],
            ['demo.fixed' => $spy],
        );
        $reopenedStore = SqliteBotStore::open($db);
        $runnerReply = (new BotRunner($compiled, $reopenedStore))->run('local', 'M1', 'compare');
        self::assertSame($reply, $runnerReply);
        self::assertSame(0, $spy->calls);

        $conflict = $this->runCli([$db, 'M1', 'changed'], 'run');
        self::assertNotSame(0, $conflict['exit']);
        self::assertStringContainsString('Conflict', $conflict['stderr']);

        $stmt = $reopenedStore->pdo()->query(
            "SELECT
                (SELECT count(*) FROM agt_turns) AS turns,
                (SELECT count(*) FROM agt_messages) AS messages,
                (SELECT count(*) FROM agt_attempts WHERE kind = 'model') AS model_attempts,
                (SELECT count(*) FROM agt_attempts WHERE kind = 'tool') AS tool_attempts"
        );
        self::assertNotFalse($stmt);
        $counts = $stmt->fetch();
        self::assertIsArray($counts);
        self::assertSame(1, $this->asInt($counts['turns'] ?? null));
        self::assertSame(2, $this->asInt($counts['messages'] ?? null));
        self::assertSame(1, $this->asInt($counts['model_attempts'] ?? null));
        self::assertSame(1, $this->asInt($counts['tool_attempts'] ?? null));
    }

    public function testMissingPortsAndScriptedMismatchFailBeforeAdmission(): void
    {
        $dir = $this->tempDir();
        $db = $dir . '/bot.sqlite';
        $specPath = $dir . '/bad.json';
        $base = json_decode((string) file_get_contents(dirname(__DIR__, 2) . '/examples/fractions.bot.json'), true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($base);

        $cases = [
            ['model', 'missing'],
            ['history', 'chatom'],
            ['tools', ['missing.read']],
            ['voice_plugin', 'voice.missing'],
            ['revision', 0],
        ];
        foreach ($cases as [$field, $value]) {
            $raw = $base;
            $raw[$field] = $value;
            file_put_contents($specPath, json_encode($raw, JSON_THROW_ON_ERROR));
            $res = $this->runCli([$db, 'M1', 'hi', '--spec', $specPath], 'run');
            self::assertNotSame(0, $res['exit']);
            self::assertFileDoesNotExist($db);
        }

        // ScriptedModel cannot masquerade as a non-demo route.
        $nonDemo = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json')->withModel('cloud.default');
        $this->expectException(DomainException::class);
        BotCompiler::compile(
            $nonDemo,
            ['example.lookup' => static fn (string $_b): array => ['ref' => 'A7:2', 'text' => 'x']],
            ['cloud.default' => new ScriptedModel()],
        );
    }

    public function testHttpModelSwapAndRestart(): void
    {
        $dir = $this->tempDir();
        $db = $dir . '/bot.sqlite';
        $sse = "data: {\"parts\":[{\"type\":\"text\",\"text\":\"hello\"}],\"finish_reason\":\"stop\",\"provider_ref\":\"real\"}\n\n";

        [$result, $requests] = $this->withMockHttpServer(200, $sse, 0, function (string $url) use ($db): array {
            $first = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
            self::assertSame(0, $first['exit'], $first['stderr']);
            $second = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
            self::assertSame(0, $second['exit'], $second['stderr']);
            self::assertSame($first['stdout'], $second['stdout']);
            $decoded = json_decode($first['stdout'], true, 512, JSON_THROW_ON_ERROR);
            self::assertIsArray($decoded);
            return $decoded;
        });

        self::assertCount(1, $requests);
        self::assertFalse($result['is_scripted']);
        self::assertIsArray($requests[0]['body']['messages'] ?? null);
        self::assertIsArray($requests[0]['body']['messages'][1] ?? null);
        self::assertIsArray($requests[0]['body']['messages'][1]['content'] ?? null);
        self::assertSame('A7:2', $requests[0]['body']['messages'][1]['content']['ref']);
        self::assertSame(['example.lookup'], $requests[0]['body']['tools']);
    }

    public function testThinHttpSseOnePhysicalRequestAndNoRetries(): void
    {
        /** @var list<array{0: int, 1: string, 2: int, 3: int, 4: int, 5: string, 6: string}> $cases */
        $cases = [
            [200, "data: {\"delta\":\"hi\"}\n\n", 0, 500, 1000, 'uncertain_after_send', 'stream_interrupted'],
            [200, "data: {\"delta\":\n\n", 0, 500, 1000, 'uncertain_after_send', 'invalid_json'],
            [429, '', 0, 500, 1000, 'refused_before_send', '429'],
            [200, '', 150, 50, 1000, 'uncertain_after_send', 'ttfb_timeout'],
            [200, '', 150, 500, 50, 'uncertain_after_send', 'total_timeout'],
        ];

        foreach ($cases as [$status, $body, $delayMs, $ttfbMs, $totalMs, $expectedStatus, $expectedDetail]) {
            $request = [
                'attempt_id' => $expectedDetail,
                'content_version' => 'v1',
                'route' => 'local.http',
                'data_region' => 'local',
                'messages' => [],
                'tools' => [],
                'limits' => [
                    'ttfb_ms' => $ttfbMs,
                    'total_ms' => $totalMs,
                    'max_output_tokens' => 100,
                    'max_cost_minor' => 0,
                ],
                'request_hash' => 'test',
            ];

            [$outcome, $requests] = $this->withMockHttpServer($status, $body, $delayMs, static function (string $url) use ($request): array {
                return (new ThinHttpSseModelPort($url, allowInsecureLoopback: true))->invokeOnce($request);
            });

            self::assertCount(1, $requests, "Expected exactly 1 physical request for {$expectedDetail}");
            self::assertSame($expectedStatus, $outcome['status']);
            if ($expectedStatus === 'refused_before_send') {
                self::assertSame($expectedDetail, $outcome['error_code'] ?? '');
            } else {
                self::assertSame($expectedDetail, $outcome['cause'] ?? '');
            }
        }

        // Verify multiline CRLF SSE + comment + UTF-8 + [DONE]
        $crlfBody = ": ping\r\n\r\ndata: {\"delta\":\r\ndata: \"да\"}\r\n\r\ndata: [DONE]\n\n";
        [$completed, $requests] = $this->withMockHttpServer(200, $crlfBody, 0, static function (string $url): array {
            return (new ThinHttpSseModelPort($url, allowInsecureLoopback: true))->invokeOnce([
                'attempt_id' => 'crlf',
                'content_version' => 'v1',
                'route' => 'local.http',
                'data_region' => 'local',
                'messages' => [],
                'tools' => [],
                'limits' => ['ttfb_ms' => 1000, 'total_ms' => 2000, 'max_output_tokens' => 64, 'max_cost_minor' => 0],
            ]);
        });
        self::assertCount(1, $requests);
        self::assertSame('completed', $completed['status']);
        self::assertSame('да', $completed['parts'][0]['text'] ?? null);
        self::assertSame('stop', $completed['finish_reason'] ?? null);
    }

    public function testFailedAndUnknownAttemptsAreNeverResent(): void
    {
        foreach ([[429, 'failed'], [200, 'unknown']] as [$status, $expectedAttemptState]) {
            $dir = $this->tempDir();
            $db = $dir . '/bot.sqlite';
            [$_res, $requests] = $this->withMockHttpServer($status, "data: {\"delta\":\"unfinished\"}\n\n", 0, function (string $url) use ($db, $expectedAttemptState): bool {
                $first = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
                self::assertNotSame(0, $first['exit']);

                $store = SqliteBotStore::open($db);
                $stmt = $store->pdo()->query("SELECT state FROM agt_attempts WHERE kind = 'model'");
                self::assertNotFalse($stmt);
                self::assertSame($expectedAttemptState, $stmt->fetchColumn());

                $store->write(static function (\PDO $pdo): void {
                    $pdo->exec("UPDATE agt_turns SET lease_until = '2000-01-01 00:00:00'");
                });
                unset($store);

                $second = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
                self::assertNotSame(0, $second['exit']);
                return true;
            });

            self::assertCount(1, $requests);
        }
    }

    public function testUncertainModelSuspendsTurnSoSubsequentTurnRunsAndOriginalIsNeverResent(): void
    {
        $dir = $this->tempDir();
        $db = $dir . '/bot.sqlite';
        $responses = [
            [200, "data: {\"delta\":\"unfinished\"}\n\n"],
            [200, "data: {\"parts\":[{\"type\":\"text\",\"text\":\"next reply\"}],\"finish_reason\":\"stop\",\"provider_ref\":\"real\"}\n\n"],
        ];

        [$m2Reply, $requests] = $this->withQueuedHttpServer($responses, function (string $url) use ($db): array {
            $first = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
            self::assertNotSame(0, $first['exit']);

            $store = SqliteBotStore::open($db);
            self::assertSame('suspended_reconciliation', $this->scalar($store, "SELECT state FROM agt_turns WHERE trigger_key = 'M1'"));
            self::assertSame('unknown', $this->scalar($store, "SELECT state FROM agt_attempts WHERE kind = 'model'"));

            $store->write(static function (\PDO $pdo): void {
                $pdo->exec("UPDATE agt_turns SET lease_until = '2000-01-01 00:00:00' WHERE trigger_key = 'M1'");
            });
            unset($store);

            $replayCli = $this->runCli([$db, 'M1', 'compare', '--http', $url], 'run');
            self::assertNotSame(0, $replayCli['exit']);

            // Subsequent trigger M2 in the same conversation must succeed.
            $second = $this->runCli([$db, 'M2', 'next', '--http', $url], 'run');
            self::assertSame(0, $second['exit'], $second['stderr']);
            $decoded = json_decode($second['stdout'], true, 512, JSON_THROW_ON_ERROR);
            self::assertIsArray($decoded);

            return $decoded;
        });

        self::assertCount(2, $requests);
        self::assertIsArray($m2Reply['outcome'] ?? null);
        self::assertIsArray($m2Reply['outcome']['parts'] ?? null);
        self::assertIsArray($m2Reply['outcome']['parts'][0] ?? null);
        self::assertSame('next reply', $m2Reply['outcome']['parts'][0]['text'] ?? null);

        $store = SqliteBotStore::open($db);
        self::assertSame('suspended_reconciliation', $this->scalar($store, "SELECT state FROM agt_turns WHERE trigger_key = 'M1'"));
        self::assertSame('completed', $this->scalar($store, "SELECT state FROM agt_turns WHERE trigger_key = 'M2'"));
        self::assertNull($store->inspect('local', 'M1'));
        self::assertSame($m2Reply, $store->inspect('local', 'M2'));

        // Crash while fenced (prior to settleAttempt) must also suspend M1 on restart and unblock M2.
        $crashDir = $this->tempDir();
        $crashDb = $crashDir . '/crash.sqlite';
        $crashSpy = new class implements ModelPort {
            public int $calls = 0;

            public function invokeOnce(array $request): array
            {
                ++$this->calls;
                return [
                    'status' => 'completed',
                    'parts' => [['type' => 'text', 'text' => 'recovered m2']],
                    'finish_reason' => 'stop',
                    'provider_ref' => 'spy',
                    'usage' => null,
                ];
            }
        };
        $spec = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json')->withModel('local.http');
        $compiled = BotCompiler::compile(
            $spec,
            ['example.lookup' => static fn (string $_b): array => ['ref' => 'A7:2', 'text' => 'x']],
            ['local.http' => $crashSpy],
        );
        $crashStore = SqliteBotStore::open($crashDb);
        $crashStore->createConversation('local', 'local', $spec->bot, $spec->revision, $compiled->policyHash);
        $turnId = (new \AgenTools\Schema\HashProfileVerifier())->hashV1('local', 'bot.turn', [$spec->bot, 'local', 'M1']);
        $deliveryId = \AgenTools\Decider\Decider::deriveDeliveryId($turnId);
        $crashStore->admitTurnLocal('local', 'M1', 'compare', $compiled->policyHash, $turnId, $deliveryId);
        $lease = $crashStore->acquireLease($turnId, '2026-01-01', '2026-01-02');
        $modelAttemptId = \AgenTools\Decider\Decider::deriveAttemptId($turnId, 1, 0);
        $crashStore->fenceAttempt($lease, [
            'id' => $modelAttemptId,
            'step' => 2,
            'attempt_no' => 1,
            'kind' => 'model',
            'idem_class' => 'read_only',
            'idem_key' => $modelAttemptId,
            'request_hash' => 'sha-256:' . str_repeat('0', 64),
        ]);
        $crashStore->write(static function (\PDO $pdo): void {
            $pdo->exec("UPDATE agt_turns SET lease_until = '2000-01-01 00:00:00'");
        });

        try {
            (new BotRunner($compiled, SqliteBotStore::open($crashDb)))->run('local', 'M1', 'compare');
            self::fail('Expected DomainException on quarantined fenced attempt');
        } catch (DomainException $e) {
            self::assertSame('attempt already consumed', $e->getMessage());
        }
        self::assertSame(0, $crashSpy->calls);
        self::assertSame('suspended_reconciliation', $this->scalar($crashStore, "SELECT state FROM agt_turns WHERE trigger_key = 'M1'"));

        $m2 = (new BotRunner($compiled, SqliteBotStore::open($crashDb)))->run('local', 'M2', 'next');
        self::assertIsArray($m2['outcome'] ?? null);
        self::assertIsArray($m2['outcome']['parts'] ?? null);
        self::assertIsArray($m2['outcome']['parts'][0] ?? null);
        self::assertSame('recovered m2', $m2['outcome']['parts'][0]['text'] ?? null);
        self::assertSame(1, $crashSpy->calls);
    }

    public function testCliLocatesConsumerAutoloaderViaProxyAndDirectVendorLayout(): void
    {
        $pkgRoot = dirname(__DIR__, 2);
        $sdkAutoload = dirname(__DIR__, 4) . '/php/vendor/autoload.php';
        $consumer = $this->tempDir();
        $vendorBot = $consumer . '/vendor/agentools/bot';
        mkdir($consumer . '/vendor/bin', 0777, true);
        mkdir($vendorBot, 0777, true);
        mkdir($consumer . '/custom', 0777, true);

        foreach (['bin', 'src', 'examples'] as $sub) {
            symlink($pkgRoot . '/' . $sub, $vendorBot . '/' . $sub);
        }

        $autoloadStub = "<?php\nreturn require " . var_export($sdkAutoload, true) . ";\n";
        file_put_contents($consumer . '/vendor/autoload.php', $autoloadStub);

        // 1. Composer proxy setting $_composer_autoload_path pointing outside vendor/
        $customAutoload = $consumer . '/custom/loader.php';
        file_put_contents($customAutoload, $autoloadStub);
        $proxyBin = $consumer . '/vendor/bin/agentools-bot';
        file_put_contents(
            $proxyBin,
            "<?php\n\$GLOBALS['_composer_autoload_path'] = " . var_export($customAutoload, true) . ";\nreturn include __DIR__ . '/../agentools/bot/bin/agentools-bot';\n",
        );

        $dbProxy = $consumer . '/proxy.sqlite';
        $runProxy = $this->execPhpScript($proxyBin, ['run', $dbProxy, 'M1', 'compare']);
        self::assertSame(0, $runProxy['exit'], $runProxy['stderr']);
        $inspectProxy = $this->execPhpScript($proxyBin, ['inspect', $dbProxy, 'M1']);
        self::assertSame(0, $inspectProxy['exit'], $inspectProxy['stderr']);
        self::assertSame($runProxy['stdout'], $inspectProxy['stdout']);

        // 2. Direct vendor/agentools/bot/bin/agentools-bot invocation without Composer proxy
        $directBin = $vendorBot . '/bin/agentools-bot';
        $dbDirect = $consumer . '/direct.sqlite';
        $runDirect = $this->execPhpScript($directBin, ['run', $dbDirect, 'M1', 'compare']);
        self::assertSame(0, $runDirect['exit'], $runDirect['stderr']);
        $replayDirect = $this->execPhpScript($directBin, ['replay', $dbDirect, 'M1', 'compare']);
        self::assertSame(0, $replayDirect['exit'], $replayDirect['stderr']);
        self::assertSame($runDirect['stdout'], $replayDirect['stdout']);
    }

    public function testNonLocalHistoryRejectedEvenWithHistoryPort(): void
    {
        $historyPort = new class implements HistorySource {
            public function snapshot(string $conversationKey): array
            {
                return ['history_cursor' => 42, 'source_revision' => 'A'];
            }

            public function read(string $conversationKey, int $historyCursor, string $sourceRevision): array
            {
                return [
                    'history_cursor' => $historyCursor,
                    'source_revision' => $sourceRevision,
                    'messages' => [],
                ];
            }
        };

        $base = json_decode((string) file_get_contents(dirname(__DIR__, 2) . '/examples/fractions.bot.json'), true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($base);
        $tools = ['example.lookup' => static fn (string $_b): array => ['ref' => 'A7:2', 'text' => 'x']];
        $models = ['demo.fixed' => new ScriptedModel()];

        foreach (['chatom', 'host_custom'] as $mode) {
            $raw = $base;
            $raw['history'] = $mode;
            /** @var array<string, mixed> $raw */
            $spec = BotSpec::fromArray($raw);
            try {
                BotCompiler::compile($spec, $tools, $models, $historyPort);
                self::fail("Expected non-local history {$mode} to be rejected even when HistorySource is passed");
            } catch (DomainException $e) {
                self::assertSame('missing_host_port: history', $e->getMessage());
            }
        }

        $localSpec = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json');
        try {
            BotCompiler::compile($localSpec, $tools, $models, $historyPort);
            self::fail('Expected local history with external HistorySource to be rejected');
        } catch (DomainException $e) {
            self::assertSame('unexpected_host_port: history', $e->getMessage());
        }
    }

    public function testComposerManifestResolvesLocalSdkWithStableMinimumStability(): void
    {
        $pkgRoot = dirname(__DIR__, 2);
        $sdkPath = realpath(dirname(__DIR__, 4) . '/php');
        self::assertIsString($sdkPath);

        $raw = file_get_contents($pkgRoot . '/composer.json');
        self::assertIsString($raw);
        $manifest = json_decode($raw, true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($manifest);
        self::assertIsArray($manifest['require'] ?? null);
        self::assertSame('^1.0', $manifest['require']['agentools/sdk'] ?? null);
        self::assertSame('stable', $manifest['minimum-stability'] ?? null);

        $composerBin = trim((string) shell_exec('command -v composer 2>/dev/null'));
        if ($composerBin === '') {
            self::fail('composer binary is required for dependency-resolution smoke check');
        }

        $installedRaw = file_get_contents($sdkPath . '/vendor/composer/installed.json');
        self::assertIsString($installedRaw);
        $installed = json_decode($installedRaw, true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($installed);

        $workDir = $this->tempDir();
        self::assertIsArray($manifest['repositories'] ?? null);
        $repositories = $manifest['repositories'];
        self::assertIsArray($repositories[0] ?? null);
        $repositories[0]['url'] = $sdkPath;

        $installedPackages = $installed['packages'] ?? [];
        self::assertIsArray($installedPackages);
        foreach ($installedPackages as $package) {
            if (!is_array($package) || !is_string($package['name'] ?? null) || !is_string($package['version'] ?? null)) {
                continue;
            }
            $entry = [
                'name' => $package['name'],
                'version' => $package['version'],
                'dist' => ['type' => 'path', 'url' => $sdkPath . '/vendor/' . $package['name']],
            ];
            foreach (['require', 'replace', 'provide'] as $field) {
                if (is_array($package[$field] ?? null) && $package[$field] !== []) {
                    $entry[$field] = $package[$field];
                }
            }
            $repositories[] = ['type' => 'package', 'package' => $entry];
        }
        $repositories[] = ['packagist.org' => false];
        $manifest['repositories'] = $repositories;

        file_put_contents(
            $workDir . '/composer.json',
            json_encode($manifest, JSON_THROW_ON_ERROR | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES),
        );

        $proc = proc_open(
            [PHP_BINARY, $composerBin, 'update', '--dry-run', '--no-interaction', '--no-plugins', '--no-scripts', '--working-dir=' . $workDir],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        self::assertIsResource($proc);
        fclose($pipes[0]);
        $stdout = (string) stream_get_contents($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exit = proc_close($proc);

        self::assertSame(0, $exit, "Composer dry-run failed:\nSTDOUT:\n{$stdout}\nSTDERR:\n{$stderr}");
        self::assertStringContainsString('Locking agentools/sdk (1.0.0)', $stdout . "\n" . $stderr);
    }

    /**
     * @param list<string> $args
     * @return array{exit: int, stdout: string, stderr: string}
     */
    private function execPhpScript(string $script, array $args): array
    {
        $proc = proc_open(array_merge([PHP_BINARY, $script], $args), [
            0 => ['pipe', 'r'],
            1 => ['pipe', 'w'],
            2 => ['pipe', 'w'],
        ], $pipes);
        self::assertIsResource($proc);
        fclose($pipes[0]);
        $stdout = (string) stream_get_contents($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exit = proc_close($proc);

        return ['exit' => $exit, 'stdout' => $stdout, 'stderr' => $stderr];
    }

    /**
     * @template T
     * @param list<array{0: int, 1: string}> $responses
     * @param callable(string): T $callback
     * @return array{0: T, 1: list<array{method: string, path: string, body: array<string, mixed>}>}
     */
    private function withQueuedHttpServer(array $responses, callable $callback): array
    {
        $dir = $this->tempDir();
        $logFile = $dir . '/requests.jsonl';
        $serverScript = <<<'PHP'
$responses = json_decode(base64_decode($argv[1]), true);
$logFile = $argv[2];
$server = stream_socket_server('tcp://127.0.0.1:0', $errno, $errstr);
if (!$server) { exit(1); }
echo stream_socket_get_name($server, false) . "\n";
fflush(STDOUT);
foreach ($responses as [$status, $body]) {
    $conn = @stream_socket_accept($server, 5);
    if (!$conn) { break; }
    stream_set_timeout($conn, 3);
    $raw = '';
    while (!str_contains($raw, "\r\n\r\n")) {
        $chunk = fread($conn, 4096);
        if ($chunk === '' || $chunk === false) { break; }
        $raw .= $chunk;
    }
    if ($raw === '') { fclose($conn); continue; }
    [$head, $rest] = explode("\r\n\r\n", $raw, 2);
    $lines = explode("\r\n", $head);
    $reqLine = explode(' ', $lines[0]);
    $contentLength = 0;
    foreach ($lines as $line) {
        if (stripos($line, 'content-length:') === 0) {
            $contentLength = (int) trim(substr($line, 15));
        }
    }
    while (strlen($rest) < $contentLength) {
        $chunk = fread($conn, $contentLength - strlen($rest));
        if ($chunk === '' || $chunk === false) { break; }
        $rest .= $chunk;
    }
    $decoded = json_decode(substr($rest, 0, $contentLength), true);
    file_put_contents($logFile, json_encode([
        'method' => $reqLine[0] ?? '',
        'path' => $reqLine[1] ?? '',
        'body' => is_array($decoded) ? $decoded : [],
    ]) . "\n", FILE_APPEND);
    @fwrite($conn, "HTTP/1.1 {$status} Test\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{$body}");
    @fclose($conn);
}
PHP;

        $proc = proc_open(
            [PHP_BINARY, '-r', $serverScript, base64_encode((string) json_encode($responses, JSON_THROW_ON_ERROR)), $logFile],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        self::assertIsResource($proc);
        fclose($pipes[0]);
        stream_set_timeout($pipes[1], 3);
        $addr = trim((string) fgets($pipes[1]));
        self::assertNotSame('', $addr, 'Mock HTTP server failed to bind');

        try {
            $result = $callback("http://{$addr}/model");
        } finally {
            proc_terminate($proc);
            fclose($pipes[1]);
            fclose($pipes[2]);
            proc_close($proc);
        }

        $requests = [];
        if (is_file($logFile)) {
            foreach (file($logFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
                $row = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
                if (is_array($row)) {
                    /** @var array{method: string, path: string, body: array<string, mixed>} $row */
                    $requests[] = $row;
                }
            }
        }

        return [$result, $requests];
    }

    private function scalar(SqliteBotStore $store, string $sql): string|int|bool|null
    {
        $stmt = $store->pdo()->query($sql);
        self::assertNotFalse($stmt);

        return $stmt->fetchColumn();
    }

    private function removeTree(string $path): void
    {
        if (is_link($path) || is_file($path)) {
            @unlink($path);
            return;
        }
        if (!is_dir($path)) {
            return;
        }
        foreach (scandir($path) ?: [] as $entry) {
            if ($entry === '.' || $entry === '..') {
                continue;
            }
            $this->removeTree($path . '/' . $entry);
        }
        @rmdir($path);
    }

    /**
     * @param list<string> $args
     * @return array{exit: int, stdout: string, stderr: string}
     */
    private function runCli(array $args, string $op): array
    {
        $bin = dirname(__DIR__, 2) . '/bin/agentools-bot';
        $cmd = array_merge([PHP_BINARY, $bin, $op], $args);
        $proc = proc_open($cmd, [
            0 => ['pipe', 'r'],
            1 => ['pipe', 'w'],
            2 => ['pipe', 'w'],
        ], $pipes);
        self::assertIsResource($proc);
        fclose($pipes[0]);
        $stdout = (string) stream_get_contents($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exit = proc_close($proc);

        return ['exit' => $exit, 'stdout' => $stdout, 'stderr' => $stderr];
    }

    /**
     * @template T
     * @param callable(string): T $callback
     * @return array{0: T, 1: list<array{method: string, path: string, body: array<string, mixed>}>}
     */
    private function withMockHttpServer(int $status, string $body, int $delayMs, callable $callback): array
    {
        $dir = $this->tempDir();
        $logFile = $dir . '/requests.jsonl';
        $serverScript = <<<'PHP'
$status = (int) $argv[1];
$body = base64_decode($argv[2]);
$delayMs = (int) $argv[3];
$logFile = $argv[4];
$server = stream_socket_server('tcp://127.0.0.1:0', $errno, $errstr);
if (!$server) { exit(1); }
$name = stream_socket_get_name($server, false);
echo $name . "\n";
fflush(STDOUT);
while ($conn = @stream_socket_accept($server, 5)) {
    stream_set_timeout($conn, 3);
    $raw = '';
    while (!str_contains($raw, "\r\n\r\n")) {
        $chunk = fread($conn, 4096);
        if ($chunk === '' || $chunk === false) { break; }
        $raw .= $chunk;
    }
    if ($raw === '') { fclose($conn); continue; }
    [$head, $rest] = explode("\r\n\r\n", $raw, 2);
    $lines = explode("\r\n", $head);
    $reqLine = explode(' ', $lines[0]);
    $contentLength = 0;
    foreach ($lines as $line) {
        if (stripos($line, 'content-length:') === 0) {
            $contentLength = (int) trim(substr($line, 15));
        }
    }
    while (strlen($rest) < $contentLength) {
        $chunk = fread($conn, $contentLength - strlen($rest));
        if ($chunk === '' || $chunk === false) { break; }
        $rest .= $chunk;
    }
    $decoded = json_decode(substr($rest, 0, $contentLength), true);
    file_put_contents($logFile, json_encode([
        'method' => $reqLine[0] ?? '',
        'path' => $reqLine[1] ?? '',
        'body' => is_array($decoded) ? $decoded : [],
    ]) . "\n", FILE_APPEND);
    if ($delayMs > 0) {
        usleep($delayMs * 1000);
    }
    @fwrite($conn, "HTTP/1.1 {$status} Test\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{$body}");
    @fclose($conn);
}
PHP;

        $proc = proc_open(
            [PHP_BINARY, '-r', $serverScript, (string) $status, base64_encode($body), (string) $delayMs, $logFile],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        self::assertIsResource($proc);
        fclose($pipes[0]);
        stream_set_timeout($pipes[1], 3);
        $addr = trim((string) fgets($pipes[1]));
        self::assertNotSame('', $addr, 'Mock HTTP server failed to bind');

        try {
            $result = $callback("http://{$addr}/model");
        } finally {
            proc_terminate($proc);
            fclose($pipes[1]);
            fclose($pipes[2]);
            proc_close($proc);
        }

        $requests = [];
        if (is_file($logFile)) {
            foreach (file($logFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
                $row = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
                if (is_array($row)) {
                    /** @var array{method: string, path: string, body: array<string, mixed>} $row */
                    $requests[] = $row;
                }
            }
        }

        return [$result, $requests];
    }

    private function asInt(mixed $value): int
    {
        self::assertTrue(is_int($value) || is_numeric($value));

        return (int) $value;
    }

    private function tempDir(): string
    {
        $dir = sys_get_temp_dir() . '/agt_runner_' . bin2hex(random_bytes(8));
        mkdir($dir, 0777, true);
        $this->tempDirs[] = $dir;

        return $dir;
    }
}

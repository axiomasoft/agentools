<?php

declare(strict_types=1);

namespace AgenTools\Bot\Tests\Unit;

use AgenTools\Bot\LoqumVoiceClient;
use AgenTools\Bot\PlayoutCalculator;
use InvalidArgumentException;
use PHPUnit\Framework\TestCase;
use RuntimeException;

if (!class_exists(PlayoutCalculator::class, false)) {
    spl_autoload_register(static function (string $class): void {
        if (str_starts_with($class, 'AgenTools\\Bot\\')) {
            $path = dirname(__DIR__, 2) . '/src/' . str_replace('\\', '/', substr($class, 14)) . '.php';
            if (is_file($path)) {
                require_once $path;
            }
        }
    });
}

final class PlayoutCalculatorTest extends TestCase
{
    private const string GOLDEN_VECTORS_JSON = <<<'JSON'
{
  "schema_version": "loqum.golden_vectors.voice_v1.v1",
  "utterance_finalize_case": {
    "input_key": "in_7",
    "segments": [
      {
        "segment_id": "seg_01",
        "position": 0,
        "text": "да",
        "start_ms": 0,
        "end_ms": 210
      },
      {
        "segment_id": "seg_02",
        "position": 1,
        "text": "да",
        "start_ms": 260,
        "end_ms": 480
      }
    ],
    "expected_joined_text": "да да",
    "expected_utf8_bytes": 9,
    "expected_code_points": 5,
    "expected_segments_canon": "[[\"seg_01\",0,\"да\"],[\"seg_02\",1,\"да\"]]",
    "expected_segments_digest": "sha-256:aea308e9b05f5f897bd34af6e1499514a7eeb9a3b5e78f6251eb734bbbf5c76e",
    "expected_hash_profile": "rfc8785-v1"
  },
  "playout_interrupted_known_duration": {
    "display_text": "Сравни ½ и ⅓ 🔎",
    "display_utf8_bytes": 27,
    "display_code_points": 14,
    "display_utf16_units": 15,
    "total_duration_ms": 1200,
    "interrupted_at_ms": 730,
    "raw_portions": [
      {
        "start": 0,
        "end": 200
      },
      {
        "start": 500,
        "end": 730
      },
      {
        "start": 0,
        "end": 200
      }
    ],
    "expected": {
      "union_played_ms": 430,
      "contiguous_prefix_ms": 200,
      "unknown_gap_ms": 300,
      "unplayed_tail_ms": 470,
      "without_word_map": {
        "heard_transcript": null,
        "heard_certainty": "unknown"
      },
      "with_word_map_example": {
        "words": [
          {
            "word": "Сравни",
            "start": 0,
            "end": 190
          },
          {
            "word": "одну",
            "start": 210,
            "end": 490
          },
          {
            "word": "вторую",
            "start": 510,
            "end": 720
          }
        ],
        "heard_transcript": "Сравни",
        "heard_certainty": "confirmed_prefix",
        "possibly_heard": [
          {
            "word": "вторую",
            "start": 510,
            "end": 720,
            "certainty": "partial"
          }
        ]
      }
    }
  },
  "playout_interrupted_streaming_unknown_duration": {
    "total_duration_ms": null,
    "interrupted_at_ms": 730,
    "raw_portions": [
      {
        "start": 0,
        "end": 200
      },
      {
        "start": 500,
        "end": 730
      }
    ],
    "expected": {
      "union_played_ms": 430,
      "contiguous_prefix_ms": 200,
      "unknown_gap_ms": 300,
      "unplayed_tail_ms": null
    }
  }
}
JSON;

    /** @var list<string> */
    private array $tempDirs = [];

    protected function tearDown(): void
    {
        foreach ($this->tempDirs as $dir) {
            foreach (glob($dir . '/*') ?: [] as $file) {
                @unlink($file);
            }
            @rmdir($dir);
        }
        $this->tempDirs = [];
    }

    public function testAllGoldenVectorsFromVoicePlayoutIntervals(): void
    {
        /** @var array<string, mixed> $vectors */
        $vectors = json_decode(self::GOLDEN_VECTORS_JSON, true, 512, JSON_THROW_ON_ERROR);

        /** @var array<string, mixed> $finalizeCase */
        $finalizeCase = $vectors['utterance_finalize_case'];
        /** @var list<array{segment_id: string, position: int, text: string, start_ms: int, end_ms: int}> $segments */
        $segments = $finalizeCase['segments'];
        $finalized = PlayoutCalculator::finalizeSegments($segments);
        self::assertSame($finalizeCase['expected_joined_text'], $finalized['text']);
        self::assertSame($finalizeCase['expected_utf8_bytes'], $finalized['utf8_bytes']);
        self::assertSame($finalizeCase['expected_code_points'], $finalized['code_points']);
        self::assertSame($finalizeCase['expected_segments_canon'], $finalized['segments_canon']);
        self::assertSame($finalizeCase['expected_segments_digest'], $finalized['segments_digest']);
        self::assertSame($finalizeCase['expected_hash_profile'], $finalized['hash_profile']);

        foreach (['playout_interrupted_known_duration', 'playout_interrupted_streaming_unknown_duration'] as $caseName) {
            /** @var array<string, mixed> $case */
            $case = $vectors[$caseName];
            /** @var list<array{start: int, end: int}> $portions */
            $portions = $case['raw_portions'];
            /** @var int $interruptedAtMs */
            $interruptedAtMs = $case['interrupted_at_ms'];
            /** @var ?int $totalDurationMs */
            $totalDurationMs = $case['total_duration_ms'];
            /** @var array<string, mixed> $expected */
            $expected = $case['expected'];

            $actual = PlayoutCalculator::calculate($portions, $interruptedAtMs, $totalDurationMs);
            foreach (['union_played_ms', 'contiguous_prefix_ms', 'unknown_gap_ms', 'unplayed_tail_ms'] as $metric) {
                self::assertSame($expected[$metric], $actual[$metric], "{$caseName}.{$metric}");
            }

            if (isset($case['display_text']) && is_string($case['display_text'])) {
                $display = $case['display_text'];
                self::assertSame($case['display_utf8_bytes'], strlen($display));
                self::assertSame($case['display_code_points'], mb_strlen($display, 'UTF-8'));
                self::assertSame($case['display_utf16_units'], intdiv(strlen((string) mb_convert_encoding($display, 'UTF-16BE', 'UTF-8')), 2));

                /** @var array<string, mixed> $withoutMap */
                $withoutMap = $expected['without_word_map'];
                self::assertSame($withoutMap['heard_transcript'], $actual['heard_transcript']);
                self::assertSame($withoutMap['heard_certainty'], $actual['heard_certainty']);

                /** @var array<string, mixed> $wordExample */
                $wordExample = $expected['with_word_map_example'];
                /** @var list<array{word: string, start: int, end: int}> $words */
                $words = $wordExample['words'];
                $mapped = PlayoutCalculator::calculate($portions, $interruptedAtMs, $totalDurationMs, $words);
                self::assertSame($wordExample['heard_transcript'], $mapped['heard_transcript']);
                self::assertSame($wordExample['heard_certainty'], $mapped['heard_certainty']);
                self::assertSame($wordExample['possibly_heard'], $mapped['possibly_heard']);
            }
        }
    }

    public function testLoqumVoiceClientAll12RoutesAndContracts(): void
    {
        $digest = 'sha-256:' . str_repeat('0', 64);
        $capabilities = [
            'contract' => 'voice-capabilities/1',
            'capabilities_digest' => $digest,
            'gateway_version' => '1',
            'closure_reasons' => ['session_closed'],
            'features' => [
                'dictation' => 'ready',
                'live_audio' => 'disabled',
                'playout_receipts' => 'ready',
                'interactive_ack' => 'ready',
                'recording' => 'disabled',
                'usage_receipt' => 'degraded',
            ],
        ];
        $receipt = [
            'receipt_id' => 'receipt',
            'attempt_ref' => 'a',
            'status' => 'final',
            'revision' => 1,
            'audio_input_ms' => 1,
            'audio_output_ms' => 1,
            'stt_chars' => 1,
            'tts_chars' => 1,
        ];

        $scriptedResponses = [
            ['200', $capabilities],
            ['200', ['session_id' => 's', 'media_epoch' => 1]],
            ['200', ['session_id' => 's', 'status' => 'closed']],
            ['200', ['state' => 'open']],
            ['200', ['state' => 'finalized']],
            ['200', ['generation_epoch' => 1, 'speak_key' => 'k']],
            ['200', ['generation_epoch' => 1, 'speak_key' => 'k']],
            ['200', ['interrupt_ack' => true]],
            ['409', ['error' => 'command_revoked']],
            ['200', ['snapshot_seq' => 48, 'tombstones' => [['closure_reason' => 'future']]]],
            ['200', ['closed' => true]],
            ['200', $receipt],
            ['404', ['error' => 'not_found']],
        ];

        [$log, $events] = $this->withGatewayServer($scriptedResponses, function (string $origin) use ($digest, $capabilities, $receipt): array {
            $client = new LoqumVoiceClient($origin, 'test', allowInsecureLoopback: true);

            self::assertSame($capabilities, $client->capabilities());
            $client->openSession(['host' => ['session_ref' => 'a/b'], 'host_capabilities_digest' => $digest]);
            $client->findSessionByRef('a/b');
            $client->openUtterance('s', 'k', [
                'mode' => 'live_stream',
                'binding_key' => 'b',
                'media_epoch' => 1,
                'auth_revision' => 0,
                'context_revision' => 0,
                'open_deadline_at' => '2026-01-01T00:00:00Z',
            ]);
            $client->finalizeUtterance('s', 'k', [
                'media_epoch' => 1,
                'auth_revision' => 0,
                'context_revision' => 0,
                'audio_evidence' => ['kind' => 'not_retained', 'reason' => 'policy'],
                'segments' => [[
                    'segment_id' => 'one',
                    'position' => 0,
                    'text' => "e\u{0301}",
                    'start_ms' => 0,
                    'end_ms' => 10,
                ]],
            ]);

            try {
                $client->speak('s', []);
                self::fail('Expected InvalidArgumentException for empty speak payload');
            } catch (InvalidArgumentException) {
            }

            try {
                $client->openSession([
                    'host' => ['session_ref' => 'x', 'school_id' => 'forbidden'],
                    'host_capabilities_digest' => $digest,
                ]);
                self::fail('Expected InvalidArgumentException for forbidden school field');
            } catch (InvalidArgumentException) {
            }

            $client->speak('s', [
                'binding_key' => 'b',
                'speak_key' => 'k',
                'host_generation_ref' => 'g',
                'media_epoch' => 1,
                'response_ref' => 'r',
                'response_version' => 1,
                'response_hash' => $digest,
                'display_text' => 'a',
                'spoken_text' => 'a',
            ]);
            $client->findSpeak('s', 'k');
            $client->interrupt('s', ['generation_epoch' => 1, 'media_epoch' => 1, 'reason' => 'stop']);

            try {
                $client->acknowledgeInteractiveCommand('s', [
                    'command_id' => 'c',
                    'command_revision' => 1,
                    'generation_epoch' => 1,
                    'observed_through_seq' => 42,
                    'ack_key' => 'k',
                    'participant_identity' => 'p',
                    'status' => 'applied',
                ]);
                self::fail('Expected 409 RuntimeException on command_revoked');
            } catch (RuntimeException $e) {
                self::assertSame(409, $e->getCode());
                self::assertStringContainsString('command_revoked', $e->getMessage());
            }

            $batch = $client->pullEvents('s', 42);
            self::assertIsArray($batch['tombstones'] ?? null);
            self::assertIsArray($batch['tombstones'][0] ?? null);
            self::assertSame('terminal_unknown', $batch['tombstones'][0]['closure_reason']);

            $client->closeSession('s', 'session_closed');
            self::assertSame($receipt, $client->readUsageReceipt('s', 'a'));
            self::assertNull($client->findSessionByRef('missing'));

            return $batch;
        });

        self::assertSame('terminal_unknown', $events['tombstones'][0]['closure_reason']);
        $expectedRoutes = [
            'GET /v1/capabilities',
            'POST /v1/sessions',
            'GET /v1/sessions/by-ref/a%2Fb',
            'PUT /v1/sessions/s/voice/utterances/k',
            'POST /v1/sessions/s/voice/utterances/k/finalize',
            'POST /v1/sessions/s/voice/speak',
            'GET /v1/sessions/s/voice/speak/k',
            'POST /v1/sessions/s/voice/interrupt',
            'POST /v1/sessions/s/voice/interactive/ack',
            'GET /v1/sessions/s/events?after_seq=42',
            'POST /v1/sessions/s/close',
            'GET /v1/sessions/s/usage?attempt=a',
            'GET /v1/sessions/by-ref/missing',
        ];
        self::assertCount(13, $log);
        foreach ($expectedRoutes as $idx => $route) {
            self::assertSame($route, $log[$idx]['route']);
            self::assertSame('Bearer test', $log[$idx]['auth']);
        }
        self::assertIsArray($log[4]['body']['segments'] ?? null);
        self::assertIsArray($log[4]['body']['segments'][0] ?? null);
        self::assertSame('é', $log[4]['body']['segments'][0]['text']);
        self::assertSame('session_closed', $log[10]['body']['reason']);
    }

    public function testFinalizeFailsExplicitlyForNonAsciiWithoutNormalizerOrPolyfill(): void
    {
        $phpProbe = $this->findPhpWithoutBuiltInIntl();
        self::assertNotNull($phpProbe, 'Expected a PHP binary supporting -n without built-in Normalizer');
        [$phpBin, $extDir] = $phpProbe;

        $responses = [['200', ['state' => 'finalized']]];
        [$log, $probeResult] = $this->withGatewayServer($responses, function (string $origin) use ($phpBin, $extDir): array {
            $repoRoot = dirname(__DIR__, 4);
            $pkgRoot = dirname(__DIR__, 2);
            $script = <<<'PHP'
$repoRoot = $argv[1];
$pkgRoot = $argv[2];
$origin = $argv[3];

spl_autoload_register(static function (string $class) use ($repoRoot, $pkgRoot): void {
    $prefixes = [
        'AgenTools\\Bot\\' => $pkgRoot . '/src/',
        'AgenTools\\' => $repoRoot . '/php/src/',
        'Mmccook\\JsonCanonicalizator\\' => $repoRoot . '/php/vendor/mmccook/php-json-canonicalization-scheme/src/',
        'Opis\\JsonSchema\\' => $repoRoot . '/php/vendor/opis/json-schema/src/',
        'Opis\\String\\' => $repoRoot . '/php/vendor/opis/string/src/',
        'Opis\\Uri\\' => $repoRoot . '/php/vendor/opis/uri/src/',
        'Symfony\\Component\\Uid\\' => $repoRoot . '/php/vendor/symfony/uid/',
    ];
    foreach ($prefixes as $prefix => $dir) {
        if (str_starts_with($class, $prefix)) {
            $file = $dir . str_replace('\\', '/', substr($class, strlen($prefix))) . '.php';
            if (is_file($file)) {
                require_once $file;
                return;
            }
        }
    }
});

if (class_exists('Normalizer')) {
    fwrite(STDERR, "Normalizer unexpectedly present\n");
    exit(2);
}

$out = [];
$ascii = \AgenTools\Bot\PlayoutCalculator::finalizeSegments([
    ['segment_id' => 's1', 'position' => 0, 'text' => 'hello', 'start_ms' => 0, 'end_ms' => 100],
]);
$out['ascii_digest'] = $ascii['segments_digest'];

foreach (['nfc' => "é", 'nfd' => "e\u{0301}"] as $label => $text) {
    try {
        \AgenTools\Bot\PlayoutCalculator::finalizeSegments([
            ['segment_id' => 's1', 'position' => 0, 'text' => $text, 'start_ms' => 0, 'end_ms' => 100],
        ]);
        fwrite(STDERR, "Expected RuntimeException for {$label}\n");
        exit(3);
    } catch (RuntimeException $e) {
        $out["calc_{$label}"] = $e::class;
    }
}

try {
    \AgenTools\Bot\PlayoutCalculator::finalizeSegments([
        ['segment_id' => 's1', 'position' => 0, 'text' => "\xFF", 'start_ms' => 0, 'end_ms' => 100],
    ]);
    fwrite(STDERR, "Expected InvalidArgumentException for invalid UTF-8\n");
    exit(4);
} catch (InvalidArgumentException $e) {
    $out['calc_bad_utf8'] = $e::class;
}

$client = new \AgenTools\Bot\LoqumVoiceClient($origin, 'test', allowInsecureLoopback: true);
foreach (['nfc' => "é", 'nfd' => "e\u{0301}"] as $label => $text) {
    try {
        $client->finalizeUtterance('s', 'k', [
            'media_epoch' => 1,
            'auth_revision' => 0,
            'context_revision' => 0,
            'audio_evidence' => ['kind' => 'not_retained', 'reason' => 'policy'],
            'segments' => [[
                'segment_id' => 's1',
                'position' => 0,
                'text' => $text,
                'start_ms' => 0,
                'end_ms' => 10,
            ]],
        ]);
        fwrite(STDERR, "Expected RuntimeException in LoqumVoiceClient for {$label}\n");
        exit(5);
    } catch (RuntimeException $e) {
        $out["client_{$label}"] = $e::class;
    }
}

$asciiVoice = $client->finalizeUtterance('s', 'k', [
    'media_epoch' => 1,
    'auth_revision' => 0,
    'context_revision' => 0,
    'audio_evidence' => ['kind' => 'not_retained', 'reason' => 'policy'],
    'segments' => [[
        'segment_id' => 's1',
        'position' => 0,
        'text' => 'hello',
        'start_ms' => 0,
        'end_ms' => 10,
    ]],
]);
$out['client_ascii_state'] = $asciiVoice['state'] ?? null;

echo json_encode($out, JSON_THROW_ON_ERROR);
PHP;

            $cmd = [
                $phpBin,
                '-n',
                '-d',
                'extension_dir=' . $extDir,
                '-d',
                'extension=mbstring',
                '-d',
                'extension=curl',
                '-r',
                $script,
                $repoRoot,
                $pkgRoot,
                $origin,
            ];
            $proc = proc_open($cmd, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
            self::assertIsResource($proc);
            fclose($pipes[0]);
            $stdout = (string) stream_get_contents($pipes[1]);
            $stderr = (string) stream_get_contents($pipes[2]);
            fclose($pipes[1]);
            fclose($pipes[2]);
            $exit = proc_close($proc);

            self::assertSame(0, $exit, $stderr);
            $decoded = json_decode($stdout, true, 512, JSON_THROW_ON_ERROR);
            self::assertIsArray($decoded);
            return $decoded;
        });

        $expectedAscii = PlayoutCalculator::finalizeSegments([
            ['segment_id' => 's1', 'position' => 0, 'text' => 'hello', 'start_ms' => 0, 'end_ms' => 100],
        ]);
        self::assertSame($expectedAscii['segments_digest'], $probeResult['ascii_digest']);
        self::assertSame(RuntimeException::class, $probeResult['calc_nfc']);
        self::assertSame(RuntimeException::class, $probeResult['calc_nfd']);
        self::assertSame(InvalidArgumentException::class, $probeResult['calc_bad_utf8']);
        self::assertSame(RuntimeException::class, $probeResult['client_nfc']);
        self::assertSame(RuntimeException::class, $probeResult['client_nfd']);
        self::assertSame('finalized', $probeResult['client_ascii_state']);
        // Only the valid ASCII finalize request reached the gateway; NFC and NFD both failed before send.
        self::assertCount(1, $log);
        self::assertIsArray($log[0]['body']['segments'] ?? null);
        self::assertIsArray($log[0]['body']['segments'][0] ?? null);
        self::assertSame('hello', $log[0]['body']['segments'][0]['text'] ?? null);
    }

    public function testFinalizeUtteranceRejectsNfcExpansionBeyondMaxLengthBeforeHttp(): void
    {
        // U+0344 (COMBINING GREEK DIALYTIKA TONOS) expands to U+0308 U+0301 under NFC (1 -> 2 code points).
        $expandingText = str_repeat("\u{0344}", 4096);
        self::assertSame(4096, mb_strlen($expandingText, 'UTF-8'));
        self::assertSame(8192, mb_strlen(PlayoutCalculator::normalizeNfc($expandingText), 'UTF-8'));

        [$log] = $this->withGatewayServer([['200', ['ok' => true]]], static function (string $baseUrl) use ($expandingText): void {
            $client = new LoqumVoiceClient($baseUrl, 'token', allowInsecureLoopback: true);
            try {
                $client->finalizeUtterance('sess_1', 'utt_1', [
                    'media_epoch' => 1,
                    'auth_revision' => 0,
                    'context_revision' => 0,
                    'audio_evidence' => ['kind' => 'not_retained', 'reason' => 'policy'],
                    'segments' => [[
                        'segment_id' => 's1',
                        'position' => 0,
                        'text' => $expandingText,
                        'start_ms' => 0,
                        'end_ms' => 1000,
                    ]],
                ]);
                self::fail('Expected InvalidArgumentException when NFC expansion exceeds 4096 code points');
            } catch (InvalidArgumentException $e) {
                self::assertStringContainsString('UtteranceFinalizeRequest', $e->getMessage());
                self::assertStringContainsString('maxLength', $e->getMessage());
            }
        });

        self::assertSame([], $log, 'LoqumVoiceClient must reject post-NFC oversized segments before making any HTTP request');
    }

    /**
     * @return array{0: string, 1: string}|null
     */
    private function findPhpWithoutBuiltInIntl(): ?array
    {
        $candidates = array_values(array_unique([PHP_BINARY, '/usr/bin/php8.5', '/usr/bin/php8.4', '/usr/bin/php']));
        foreach ($candidates as $bin) {
            if (!is_executable($bin)) {
                continue;
            }
            $probe = proc_open(
                [$bin, '-r', 'echo ini_get("extension_dir");'],
                [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
                $pipes,
            );
            if (!is_resource($probe)) {
                continue;
            }
            fclose($pipes[0]);
            $extDir = trim((string) stream_get_contents($pipes[1]));
            fclose($pipes[1]);
            fclose($pipes[2]);
            if (proc_close($probe) !== 0 || $extDir === '') {
                continue;
            }

            $check = proc_open(
                [
                    $bin,
                    '-n',
                    '-d',
                    'extension_dir=' . $extDir,
                    '-d',
                    'extension=mbstring',
                    '-d',
                    'extension=curl',
                    '-r',
                    'exit(!class_exists("Normalizer") && function_exists("mb_check_encoding") && function_exists("curl_init") ? 0 : 1);',
                ],
                [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
                $pipes2,
            );
            if (!is_resource($check)) {
                continue;
            }
            fclose($pipes2[0]);
            fclose($pipes2[1]);
            fclose($pipes2[2]);
            if (proc_close($check) === 0) {
                return [$bin, $extDir];
            }
        }

        return null;
    }

    /**
     * @template T
     * @param list<array{0: string, 1: array<string, mixed>}> $responses
     * @param callable(string): T $callback
     * @return array{0: list<array{route: string, auth: string, body: array<string, mixed>}>, 1: T}
     */
    private function withGatewayServer(array $responses, callable $callback): array
    {
        $dir = sys_get_temp_dir() . '/agt_loqum_' . bin2hex(random_bytes(8));
        mkdir($dir, 0777, true);
        $this->tempDirs[] = $dir;
        $logFile = $dir . '/requests.jsonl';

        $script = <<<'PHP'
$responses = json_decode(base64_decode($argv[1]), true);
$logFile = $argv[2];
$server = stream_socket_server('tcp://127.0.0.1:0', $errno, $errstr);
if (!$server) { exit(1); }
echo stream_socket_get_name($server, false) . "\n";
fflush(STDOUT);
foreach ($responses as [$status, $payload]) {
    $conn = @stream_socket_accept($server, 5);
    if (!$conn) { break; }
    stream_set_timeout($conn, 3);
    $raw = '';
    while (!str_contains($raw, "\r\n\r\n")) {
        $chunk = fread($conn, 4096);
        if ($chunk === '' || $chunk === false) { break; }
        $raw .= $chunk;
    }
    [$head, $rest] = explode("\r\n\r\n", $raw, 2);
    $lines = explode("\r\n", $head);
    $reqParts = explode(' ', $lines[0]);
    $route = ($reqParts[0] ?? '') . ' ' . ($reqParts[1] ?? '');
    $auth = '';
    $len = 0;
    foreach ($lines as $line) {
        if (stripos($line, 'authorization:') === 0) {
            $auth = trim(substr($line, 14));
        } elseif (stripos($line, 'content-length:') === 0) {
            $len = (int) trim(substr($line, 15));
        }
    }
    while (strlen($rest) < $len) {
        $chunk = fread($conn, $len - strlen($rest));
        if ($chunk === '' || $chunk === false) { break; }
        $rest .= $chunk;
    }
    $decoded = $len > 0 ? json_decode(substr($rest, 0, $len), true) : [];
    file_put_contents($logFile, json_encode([
        'route' => $route,
        'auth' => $auth,
        'body' => is_array($decoded) ? $decoded : [],
    ]) . "\n", FILE_APPEND);
    $json = json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    @fwrite($conn, "HTTP/1.1 {$status} Test\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{$json}");
    @fclose($conn);
}
PHP;

        $proc = proc_open(
            [PHP_BINARY, '-r', $script, base64_encode((string) json_encode($responses, JSON_THROW_ON_ERROR)), $logFile],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        self::assertIsResource($proc);
        fclose($pipes[0]);
        stream_set_timeout($pipes[1], 3);
        $addr = trim((string) fgets($pipes[1]));
        self::assertNotSame('', $addr);

        try {
            $result = $callback("http://{$addr}");
        } finally {
            proc_terminate($proc);
            fclose($pipes[1]);
            fclose($pipes[2]);
            proc_close($proc);
        }

        $log = [];
        if (is_file($logFile)) {
            foreach (file($logFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
                $row = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
                if (is_array($row)) {
                    /** @var array{route: string, auth: string, body: array<string, mixed>} $row */
                    $log[] = $row;
                }
            }
        }

        return [$log, $result];
    }
}

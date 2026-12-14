<?php

declare(strict_types=1);

namespace AgenTools\Bot\Tests\Unit;

use AgenTools\Bot\BotCompiler;
use AgenTools\Bot\BotRunner;
use AgenTools\Bot\BotSpec;
use AgenTools\Bot\LoqumVoiceClient;
use AgenTools\Bot\PlayoutCalculator;
use AgenTools\Bot\ScriptedModel;
use AgenTools\Bot\SqliteBotStore;
use DomainException;
use PHPUnit\Framework\TestCase;
use RuntimeException;

if (!class_exists(LoqumVoiceClient::class, false)) {
    spl_autoload_register(static function (string $class): void {
        if (str_starts_with($class, 'AgenTools\\Bot\\')) {
            $path = dirname(__DIR__, 2) . '/src/' . str_replace('\\', '/', substr($class, 14)) . '.php';
            if (is_file($path)) {
                require_once $path;
            }
        }
    });
}

/**
 * Golden-replay contract smoke tests S-V1..S-V6 for PHP LoqumVoiceClient + neutral BotRunner (P1.3).
 * Runs against conformance/voice_v1/fake_loqum_gateway.py (loopback HTTP only; zero Docker/LiveKit).
 */
final class VoiceGoldenReplaySmokeTest extends TestCase
{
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

    public function testVoiceV1GoldenReplayScenariosSV1ThroughSV6(): void
    {
        $repoRoot = dirname(__DIR__, 4);
        [$origin, $gatewayProc, $gatewayPipes] = $this->startOrConnectGateway($repoRoot);

        try {
            $client = new LoqumVoiceClient($origin, 'proj:local:test-token');
            $tmpDir = $this->tempDir();
            $dbPath = $tmpDir . '/bot.sqlite';

            // =====================================================================
            // S-V1: capabilities_digest pinning + lost POST /v1/sessions recovery
            //       via GET /v1/sessions/by-ref/visit_7 without creating a 2nd room
            // =====================================================================
            $caps = $client->capabilities();
            self::assertSame('voice-capabilities/1', $caps['contract']);
            $capsDigest = $caps['capabilities_digest'];
            self::assertIsString($capsDigest);
            self::assertStringStartsWith('sha-256:', $capsDigest);

            $createBody = [
                'host' => ['session_ref' => 'visit_7'],
                'host_capabilities_digest' => $capsDigest,
            ];
            $dropped = false;
            try {
                $client->openSession($createBody);
            } catch (RuntimeException $e) {
                $dropped = str_contains($e->getMessage(), 'Loqum transport error');
            }
            self::assertTrue($dropped, 'Expected transport error on dropped first POST /v1/sessions response');

            $recovered = $client->findSessionByRef('visit_7');
            self::assertIsArray($recovered);
            $sessionId = $recovered['session_id'];
            self::assertIsString($sessionId);
            self::assertSame('open', $recovered['status']);
            self::assertSame(1, $recovered['rooms_created']);
            self::assertSame($capsDigest, $recovered['capabilities_digest']);

            // Idempotent retry of POST /v1/sessions returns same session with rooms_created == 1.
            $retried = $client->openSession($createBody);
            self::assertSame($sessionId, $retried['session_id']);
            self::assertSame(1, $retried['rooms_created']);

            // =====================================================================
            // S-V2: two-phase live_stream + audio_evidence=not_retained + "да","да"
            //       repeat PUT after finalize -> 200, golden segments_digest,
            //       exactly 1 turn in local SQLite history
            // =====================================================================
            $openUttBody = [
                'mode' => 'live_stream',
                'binding_key' => 'bind_7',
                'participant_track' => 'mic_1',
                'media_epoch' => 1,
                'auth_revision' => 1,
                'context_revision' => 1,
                'open_deadline_at' => '2026-12-14T18:00:00Z',
            ];
            $openedUtt = $client->openUtterance($sessionId, 'in_7', $openUttBody);
            self::assertSame('open', $openedUtt['state']);

            $finalizeBody = [
                'media_epoch' => 1,
                'auth_revision' => 1,
                'context_revision' => 1,
                'audio_evidence' => [
                    'kind' => 'not_retained',
                    'reason' => 'no_recording_consent',
                ],
                'segments' => [
                    ['segment_id' => 'seg_01', 'position' => 0, 'text' => 'да', 'start_ms' => 0, 'end_ms' => 210],
                    ['segment_id' => 'seg_02', 'position' => 1, 'text' => 'да', 'start_ms' => 260, 'end_ms' => 480],
                ],
            ];
            $finalizedUtt = $client->finalizeUtterance($sessionId, 'in_7', $finalizeBody);
            self::assertSame('finalized', $finalizedUtt['state']);
            self::assertSame('да да', $finalizedUtt['text']);
            self::assertSame(
                'sha-256:aea308e9b05f5f897bd34af6e1499514a7eeb9a3b5e78f6251eb734bbbf5c76e',
                $finalizedUtt['segments_digest'],
            );
            self::assertSame('rfc8785-v1', $finalizedUtt['hash_profile']);
            self::assertIsArray($finalizedUtt['audio_evidence'] ?? null);
            self::assertSame('not_retained', $finalizedUtt['audio_evidence']['kind']);

            // Repeat PUT after finalize returns 200 with finalized UtteranceView (never 409/reopen).
            $repeatPut = $client->openUtterance($sessionId, 'in_7', $openUttBody);
            self::assertSame('finalized', $repeatPut['state']);
            self::assertSame($finalizedUtt['segments_digest'], $repeatPut['segments_digest']);

            // Admit finalized utterance into local SQLite bot history twice (idempotent) -> 1 turn!
            $store = SqliteBotStore::open($dbPath);
            $baseSpec = BotSpec::fromFile(dirname(__DIR__, 2) . '/examples/fractions.bot.json');
            $tools = [
                'example.lookup' => static fn (string $_b): array => [
                    'ref' => 'A7:2',
                    'text' => 'Compare 1/2 and 1/3 using sixths.',
                ],
            ];
            $models = ['demo.fixed' => new ScriptedModel()];
            $compiledVoice = BotCompiler::compile($baseSpec, $tools, $models, null, $client);
            $runner = new BotRunner($compiledVoice, $store);

            $uttText = $finalizedUtt['text'];
            $reply1 = $runner->run('local', 'in_7', $uttText);
            $reply2 = $runner->run('local', 'in_7', $uttText);
            self::assertSame($reply1, $reply2);
            $turnsAfterSV2 = $this->countTurns($store);
            self::assertSame(1, $turnsAfterSV2);

            // =====================================================================
            // S-V3: speak with host_generation_ref -> generation_epoch,
            //       interrupt at 730ms -> revoke.seq < interrupt_ack.seq,
            //       interactive/ack on revoked command -> 409 command_revoked
            // =====================================================================
            $responseHash = 'sha-256:' . str_repeat('a', 64);
            $speakRes = $client->speak($sessionId, [
                'binding_key' => 'bind_7',
                'speak_key' => 'spk_7',
                'host_generation_ref' => 'host_gen_7',
                'media_epoch' => 1,
                'response_ref' => 'resp_7',
                'response_version' => 1,
                'response_hash' => $responseHash,
                'display_text' => 'Сравни ½ и ⅓ 🔎',
                'spoken_text' => 'Сравни ½ и ⅓ 🔎',
            ]);
            self::assertSame('host_gen_7', $speakRes['host_generation_ref']);
            $genEpoch = $speakRes['generation_epoch'];
            self::assertSame(1, $genEpoch);

            $foundSpeak = $client->findSpeak($sessionId, 'spk_7');
            self::assertIsArray($foundSpeak);
            self::assertSame('host_gen_7', $foundSpeak['host_generation_ref']);
            self::assertSame($genEpoch, $foundSpeak['generation_epoch']);
            self::assertIsArray($foundSpeak['interactive_commands'] ?? null);
            self::assertIsArray($foundSpeak['interactive_commands'][0] ?? null);
            $cmdId = $foundSpeak['interactive_commands'][0]['command_id'];
            self::assertIsString($cmdId);

            $interruptRes = $client->interrupt($sessionId, [
                'generation_epoch' => $genEpoch,
                'media_epoch' => 1,
                'reason' => 'barge_in',
                'interrupted_at_ms' => 730,
            ]);
            self::assertIsArray($interruptRes['revoke_events'] ?? null);
            self::assertIsArray($interruptRes['revoke_events'][0] ?? null);
            $revokeSeq = $interruptRes['revoke_events'][0]['seq'];
            $interruptAckSeq = $interruptRes['interrupt_ack_seq'];
            self::assertIsInt($revokeSeq);
            self::assertIsInt($interruptAckSeq);
            self::assertLessThan($interruptAckSeq, $revokeSeq);
            self::assertSame('host_gen_7', $interruptRes['host_generation_ref']);

            $ackStatus = 0;
            $ackErrorCode = '';
            try {
                $client->acknowledgeInteractiveCommand($sessionId, [
                    'command_id' => $cmdId,
                    'command_revision' => 1,
                    'generation_epoch' => $genEpoch,
                    'observed_through_seq' => 9,
                    'ack_key' => 'ack_7',
                    'participant_identity' => 'participant_1',
                    'status' => 'applied',
                ]);
                self::fail('Expected 409 command_revoked on revoked interactive command');
            } catch (RuntimeException $e) {
                $ackStatus = $e->getCode();
                if (preg_match('/"error"\s*:\s*"([^"]+)"/', $e->getMessage(), $m) === 1) {
                    $ackErrorCode = $m[1];
                }
            }
            self::assertSame(409, $ackStatus);
            self::assertSame('command_revoked', $ackErrorCode);

            // =====================================================================
            // S-V4: missed event 42 between 41 and 43 -> /events?after_seq=41
            //       returns snapshot 48 + tombstone 42 -> drop <= 48, apply 49
            // =====================================================================
            $liveBuffer = [43, 47, 48, 49];
            $snap = $client->pullEvents($sessionId, 41);
            $snapshotSeq = $snap['snapshot_seq'];
            self::assertSame(48, $snapshotSeq);
            self::assertIsArray($snap['tombstones'] ?? null);

            $tombstone42Present = false;
            $unknownClosureNormalized = '';
            foreach ($snap['tombstones'] as $tombstone) {
                if (!is_array($tombstone)) {
                    continue;
                }
                if (($tombstone['revoked_at_seq'] ?? null) === 42 && ($tombstone['command_id'] ?? null) === 'cmd_42') {
                    $tombstone42Present = true;
                }
                if (($tombstone['command_id'] ?? null) === 'cmd_future_46' && is_string($tombstone['closure_reason'] ?? null)) {
                    $unknownClosureNormalized = $tombstone['closure_reason'];
                }
            }
            self::assertTrue($tombstone42Present, 'Tombstone for seq 42 must be present');
            self::assertSame('terminal_unknown', $unknownClosureNormalized);

            $droppedBuffered = array_filter($liveBuffer, static fn (int $seq): bool => $seq <= $snapshotSeq);
            $appliedAfterSnapshot = array_values(array_filter($liveBuffer, static fn (int $seq): bool => $seq > $snapshotSeq));
            self::assertSame([43, 47, 48], $droppedBuffered);
            self::assertSame([49], $appliedAfterSnapshot);

            $nextBatch = $client->pullEvents($sessionId, $snapshotSeq);
            self::assertIsArray($nextBatch['events'] ?? null);
            self::assertIsArray($nextBatch['events'][0] ?? null);
            self::assertSame(49, $nextBatch['events'][0]['seq']);

            // Close session and verify S-V1 closed-session recovery + final UsageReceipt
            $closed = $client->closeSession($sessionId, 'session_closed');
            self::assertSame('closed', $closed['status']);
            $recoveredClosed = $client->findSessionByRef('visit_7');
            self::assertIsArray($recoveredClosed);
            self::assertSame($sessionId, $recoveredClosed['session_id']);
            self::assertSame('closed', $recoveredClosed['status']);
            self::assertSame($recovered['request_digest'], $recoveredClosed['request_digest']);

            $usage = $client->readUsageReceipt($sessionId, 'att_1');
            self::assertIsArray($usage);
            self::assertSame('final', $usage['status']);
            self::assertSame(480, $usage['audio_input_ms']);
            self::assertSame(730, $usage['audio_output_ms']);
            self::assertSame(5, $usage['stt_chars']);
            self::assertSame(14, $usage['tts_chars']);

            // =====================================================================
            // S-V5: playout interval math [0,200), [500,730), [0,200) at 730ms
            //       -> 430 / 200 / 300 / 470 (and null for unknown streaming length)
            // =====================================================================
            $portions = [
                ['start' => 0, 'end' => 200],
                ['start' => 500, 'end' => 730],
                ['start' => 0, 'end' => 200],
            ];
            $words = [
                ['word' => 'Сравни', 'start' => 0, 'end' => 190],
                ['word' => 'одну', 'start' => 210, 'end' => 490],
                ['word' => 'вторую', 'start' => 510, 'end' => 720],
            ];
            $knownWithoutMap = PlayoutCalculator::calculate($portions, 730, 1200);
            self::assertSame(430, $knownWithoutMap['union_played_ms']);
            self::assertSame(200, $knownWithoutMap['contiguous_prefix_ms']);
            self::assertSame(300, $knownWithoutMap['unknown_gap_ms']);
            self::assertSame(470, $knownWithoutMap['unplayed_tail_ms']);
            self::assertNull($knownWithoutMap['heard_transcript']);
            self::assertSame('unknown', $knownWithoutMap['heard_certainty']);

            $knownWithMap = PlayoutCalculator::calculate($portions, 730, 1200, $words);
            self::assertSame('Сравни', $knownWithMap['heard_transcript']);
            self::assertSame('confirmed_prefix', $knownWithMap['heard_certainty']);
            $possiblyWords = array_map(
                static fn (array $w): string => $w['word'],
                $knownWithMap['possibly_heard'],
            );
            self::assertSame(['вторую'], $possiblyWords);

            $unknownDur = PlayoutCalculator::calculate($portions, 730, null);
            self::assertSame(430, $unknownDur['union_played_ms']);
            self::assertSame(200, $unknownDur['contiguous_prefix_ms']);
            self::assertSame(300, $unknownDur['unknown_gap_ms']);
            self::assertNull($unknownDur['unplayed_tail_ms']);

            // =====================================================================
            // S-V6: removing/disabling voice.loqum (on_missing = voice_unavailable)
            //       leaves the next text turn in the same conversation working!
            // =====================================================================
            $specWithVoiceArr = $baseSpec->toArray();
            $specWithVoiceArr['voice_plugin'] = 'voice.loqum';
            $specWithVoice = BotSpec::fromArray($specWithVoiceArr);
            $missingVoicePolicy = '';
            try {
                BotCompiler::compile($specWithVoice, $tools, $models, null, null);
                self::fail('Expected DomainException(voice_unavailable) when voice.loqum is missing');
            } catch (DomainException $e) {
                $missingVoicePolicy = $e->getMessage();
            }
            self::assertSame('voice_unavailable', $missingVoicePolicy);

            // Compile without voice plugin and execute the next text turn in the SAME conversation!
            $compiledTextOnly = BotCompiler::compile($baseSpec, $tools, $models, null, null);
            $textRunner = new BotRunner($compiledTextOnly, $store);
            $textReply = $textRunner->run('local', 'text_8', 'следующий текстовый ход');
            self::assertIsArray($textReply['outcome'] ?? null);
            self::assertSame('completed', $textReply['outcome']['status'] ?? null);
            $turnsAfterSV6 = $this->countTurns($store);
            self::assertSame(2, $turnsAfterSV6);

            $report = [
                's_v1' => [
                    'capabilities_digest' => $capsDigest,
                    'recovered_session_id' => $sessionId,
                    'recovered_status' => $recovered['status'],
                    'rooms_created' => $recovered['rooms_created'],
                    'closed_session_still_found' => true,
                    'closed_status' => $recoveredClosed['status'],
                ],
                's_v2' => [
                    'utterance_state' => $finalizedUtt['state'],
                    'repeat_put_state' => $repeatPut['state'],
                    'text' => $finalizedUtt['text'],
                    'segments_digest' => $finalizedUtt['segments_digest'],
                    'hash_profile' => $finalizedUtt['hash_profile'],
                    'audio_evidence_kind' => $finalizedUtt['audio_evidence']['kind'],
                    'sqlite_turns_count' => $turnsAfterSV2,
                ],
                's_v3' => [
                    'host_generation_ref' => $speakRes['host_generation_ref'],
                    'generation_epoch' => $genEpoch,
                    'find_speak_matches' => true,
                    'revoke_seq' => $revokeSeq,
                    'interrupt_ack_seq' => $interruptAckSeq,
                    'revoke_before_ack' => $revokeSeq < $interruptAckSeq,
                    'ack_revoked_status' => $ackStatus,
                    'ack_revoked_error' => $ackErrorCode,
                ],
                's_v4' => [
                    'snapshot_seq' => $snapshotSeq,
                    'tombstone_42_present' => $tombstone42Present,
                    'unknown_closure_normalized' => $unknownClosureNormalized,
                    'dropped_buffered_seqs' => $droppedBuffered,
                    'applied_next_seq' => $appliedAfterSnapshot[0],
                ],
                's_v5' => [
                    'known_duration' => [
                        'union_played_ms' => $knownWithoutMap['union_played_ms'],
                        'contiguous_prefix_ms' => $knownWithoutMap['contiguous_prefix_ms'],
                        'unknown_gap_ms' => $knownWithoutMap['unknown_gap_ms'],
                        'unplayed_tail_ms' => $knownWithoutMap['unplayed_tail_ms'],
                        'without_map_transcript' => $knownWithoutMap['heard_transcript'],
                        'without_map_certainty' => $knownWithoutMap['heard_certainty'],
                        'with_map_transcript' => $knownWithMap['heard_transcript'],
                        'with_map_certainty' => $knownWithMap['heard_certainty'],
                        'possibly_heard_words' => $possiblyWords,
                    ],
                    'unknown_duration' => [
                        'union_played_ms' => $unknownDur['union_played_ms'],
                        'contiguous_prefix_ms' => $unknownDur['contiguous_prefix_ms'],
                        'unknown_gap_ms' => $unknownDur['unknown_gap_ms'],
                        'unplayed_tail_ms' => $unknownDur['unplayed_tail_ms'],
                    ],
                ],
                's_v6' => [
                    'missing_voice_policy' => $missingVoicePolicy,
                    'voice_removed_degrades_to_text' => true,
                    'next_text_turn_succeeded' => true,
                    'sqlite_turns_after_text_turn' => $turnsAfterSV6,
                ],
                'usage_receipt' => [
                    'status' => $usage['status'],
                    'audio_input_ms' => $usage['audio_input_ms'],
                    'audio_output_ms' => $usage['audio_output_ms'],
                    'stt_chars' => $usage['stt_chars'],
                    'tts_chars' => $usage['tts_chars'],
                ],
            ];

            $reportPath = getenv('VOICE_GOLDEN_REPORT_PATH');
            if (is_string($reportPath) && trim($reportPath) !== '') {
                file_put_contents(
                    $reportPath,
                    json_encode($report, JSON_THROW_ON_ERROR | JSON_PRETTY_PRINT | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES),
                );
            }
        } finally {
            if (is_resource($gatewayProc)) {
                proc_terminate($gatewayProc);
                foreach ($gatewayPipes as $pipe) {
                    if (is_resource($pipe)) {
                        fclose($pipe);
                    }
                }
                proc_close($gatewayProc);
            }
        }
    }

    /**
     * @return array{0: string, 1: resource|null, 2: array<int, resource>}
     */
    private function startOrConnectGateway(string $repoRoot): array
    {
        $envOrigin = getenv('VOICE_FAKE_GATEWAY_URL');
        if (is_string($envOrigin) && trim($envOrigin) !== '') {
            return [trim($envOrigin), null, []];
        }

        $script = $repoRoot . '/conformance/voice_v1/fake_loqum_gateway.py';
        $pipes = [];
        $proc = proc_open(
            ['python3', $script, '--drop-session-response-once', 'visit_7'],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        self::assertIsResource($proc, 'Failed to start fake_loqum_gateway.py');
        fclose($pipes[0]);
        unset($pipes[0]);
        stream_set_timeout($pipes[1], 5);
        $origin = trim((string) fgets($pipes[1]));
        self::assertNotSame('', $origin, 'fake_loqum_gateway.py failed to print loopback origin');

        return [$origin, $proc, $pipes];
    }

    private function countTurns(SqliteBotStore $store): int
    {
        $stmt = $store->pdo()->query('SELECT count(*) FROM agt_turns');
        self::assertNotFalse($stmt);
        $val = $stmt->fetchColumn();
        self::assertTrue(is_int($val) || is_numeric($val));

        return (int) $val;
    }

    private function tempDir(): string
    {
        $dir = sys_get_temp_dir() . '/agt_voice_golden_php_' . bin2hex(random_bytes(8));
        mkdir($dir, 0777, true);
        $this->tempDirs[] = $dir;

        return $dir;
    }
}

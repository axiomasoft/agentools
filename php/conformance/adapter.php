<?php

declare(strict_types=1);

require __DIR__ . '/bootstrap.php';
require __DIR__ . '/HarnessToolPort.php';
require __DIR__ . '/SdkProjectionCatalog.php';
require __DIR__ . '/SdkConformanceEngine.php';

use AgenTools\Conformance\SdkConformanceEngine;
use AgenTools\Idempotency\ArgumentsFingerprint;
use AgenTools\Schema\Canonicalizer;
use AgenTools\Schema\HashProfileVerifier;

$engine = new SdkConformanceEngine();
$protocol = null;
$revision = null;
$goldenPairs = [];
$declaredLevel = readDeclaredLevel();
$fixedClock = '2000-01-01T00:00:00Z';
$fixedSeed = 'agentools-conformance';

while (($line = fgets(STDIN)) !== false) {
    try {
        $message = json_decode($line, true, Canonicalizer::MAX_DEPTH + 2, JSON_THROW_ON_ERROR);
        if (!is_array($message)) {
            throw new RuntimeException('harness message must be an object');
        }

        switch ($message['type'] ?? null) {
            case 'start':
                $protocol = $message['harness_protocol_version'] ?? null;
                $revision = $message['spec_rev'] ?? null;
                if ($protocol !== '1.1' || !in_array($revision, ['v1'], true)) {
                    throw new RuntimeException('unsupported harness protocol or revision');
                }
                $engine->bindSpecRevision($revision);
                emit([
                    'type' => 'ready',
                    'sdk' => 'agentools/sdk',
                    'spec_rev' => $revision,
                    'declared_level' => $declaredLevel,
                ]);
                break;
            case 'config':
                $fixedClock = is_string($message['fixed_clock'] ?? null) ? $message['fixed_clock'] : $fixedClock;
                $fixedSeed = is_string($message['fixed_seed'] ?? null) ? $message['fixed_seed'] : $fixedSeed;
                $engine->configure($fixedClock, $fixedSeed);
                break;
            case 'golden_pair':
                // Validate before losing duplicate names or rounding integer literals.
                validateGoldenPair($line);
                $message['input'] = json_decode($line, false, Canonicalizer::MAX_DEPTH + 2, JSON_THROW_ON_ERROR)->input;
                $goldenPairs[$message['vector_id'] ?? ''] = $message;
                break;
            case 'run':
                if ($protocol === null || $revision === null || !is_string($message['vector_id'] ?? null) || !is_array($message['vector'] ?? null)) {
                    throw new RuntimeException('run before start or malformed run');
                }
                if (isset($goldenPairs[$message['vector_id']])) {
                    $pair = $goldenPairs[$message['vector_id']];
                    $golden = (string) $pair['golden'];
                    $canonicalizer = new Canonicalizer();
                    $eol = str_ends_with($golden, "\r\n") ? "\r\n" : (str_ends_with($golden, "\n") ? "\n" : '');
                    $goldenBody = $eol === '' ? $golden : substr($golden, 0, -strlen($eol));
                    $computed = str_starts_with($goldenBody, 'sha-256:')
                        ? ArgumentsFingerprint::fromArguments($pair['input'], $canonicalizer)->value
                        : $canonicalizer->canonicalize($pair['input']);
                    $matches = $computed === $goldenBody;
                    emit([
                        'type' => 'result',
                        'vector_id' => $message['vector_id'],
                        'outcome' => $matches ? 'completed' : 'failed',
                        'final_state' => $matches ? 'completed' : 'failed',
                        'canonical' => $computed . $eol,
                        'canonical_golden' => $golden,
                    ]);
                    break;
                }
                $engine = new SdkConformanceEngine();
                $engine->bindSpecRevision($revision);
                $engine->configure($fixedClock, $fixedSeed);
                $engine->run($message['vector_id'], $message['vector'], static function (array $out): array {
                    emit($out);
                    $reply = fgets(STDIN);
                    if ($reply === false) {
                        throw new RuntimeException('runner closed probe channel');
                    }
                    $decoded = json_decode($reply, true, 512, JSON_THROW_ON_ERROR);
                    if (!is_array($decoded) || ($decoded['type'] ?? null) !== 'probe_result') {
                        throw new RuntimeException('invalid probe response');
                    }
                    return $decoded;
                }, static fn (array $out): null => emit($out));
                break;
            case 'stop':
                exit(0);
            default:
                throw new RuntimeException('unknown harness message');
        }
    } catch (Throwable $error) {
        // The outer decoder can reject raw golden input before HashProfileVerifier.
        $reason = $error instanceof JsonException ? match ($error->getCode()) {
            JSON_ERROR_UTF16 => 'invalid_unicode_surrogate',
            JSON_ERROR_DEPTH => 'maximum_depth_exceeded',
            default => 'invalid_json',
        } : $error->getMessage();
        fwrite(STDERR, 'php sdk adapter: ' . $reason . "\n");
        exit(2);
    }
}

/** Validate each raw member separately so the NDJSON wrapper costs no input depth. */
function validateGoldenPair(string $line): void
{
    // json_decode already checked syntax. Ignore punctuation inside JSON strings.
    $tokens = '~"(?:[^"\\\\]++|\\\\.)*+"(*SKIP)(*F)|[][{}:,]~';
    if (preg_match_all($tokens, $line, $matches, PREG_OFFSET_CAPTURE) === false) {
        throw new RuntimeException('invalid_json');
    }
    $verifier = new HashProfileVerifier();
    $depth = 0;
    $names = [];
    $start = 0;
    foreach ($matches[0] as [$token, $offset]) {
        if ($depth === 1 && $token === ':') {
            $name = json_decode(substr($line, $start, $offset - $start), false, 2, JSON_THROW_ON_ERROR);
            if (isset($names[$name])) {
                throw new RuntimeException('duplicate_object_key');
            }
            $names[$name] = true;
            $start = $offset + 1;
        } elseif ($depth === 1 && ($token === ',' || $token === '}')) {
            $verifier->canonicalizeJson(substr($line, $start, $offset - $start));
            $start = $offset + 1;
        }
        if ($token === '{' || $token === '[') {
            if ($depth === 0) {
                $start = $offset + 1;
            }
            ++$depth;
        } elseif ($token === '}' || $token === ']') {
            --$depth;
        }
    }
    if (!isset($names['input'])) {
        throw new RuntimeException('missing input');
    }
}

function readDeclaredLevel(): string
{
    $manifest = json_decode((string) file_get_contents(dirname(__DIR__) . '/composer.json'), true, 512, JSON_THROW_ON_ERROR);
    $level = $manifest['extra']['agentools']['declared_level'] ?? 'L1';
    return is_string($level) && $level !== '' ? $level : 'L1';
}

/** @param array<string,mixed> $message */
function emit(array $message): void
{
    echo json_encode($message, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR) . "\n";
    flush();
}

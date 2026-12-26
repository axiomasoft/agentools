<?php

declare(strict_types=1);

require dirname(__DIR__, 3) . '/php/vendor/autoload.php';
require __DIR__ . '/ReferenceEngine.php';
require __DIR__ . '/CompiledReference.php';

use AgenTools\Idempotency\ArgumentsFingerprint;
use AgenTools\Reference\ReferenceEngine;
use AgenTools\Schema\Canonicalizer;

/**
 * Внешняя оболочка эталона намеренно владеет только JSONL-протоколом. Семантика
 * получает только нормативный scope и given/script, поэтому presentation metadata
 * fixture не может стать oracle для SUT.
 */
$engine = new ReferenceEngine();
$protocol = null;
$revision = null;
$goldenPairs = [];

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
                emit(['type' => 'ready', 'sdk' => 'agentools/reference', 'spec_rev' => $revision, 'declared_level' => 'L3']);
                break;
            case 'config':
                $engine->configure($message['fixed_clock'] ?? null, $message['fixed_seed'] ?? null);
                break;
            case 'golden_pair':
                $canonicalizer = new Canonicalizer();
                // Reject duplicate keys in the raw JSON envelope before decoding.
                $canonicalizer->canonicalizeJson($line);
                $decodedPair = json_decode($line, false, Canonicalizer::MAX_DEPTH + 2, JSON_THROW_ON_ERROR);
                if (!$decodedPair instanceof stdClass || !property_exists($decodedPair, 'input')) {
                    throw new RuntimeException('golden_pair missing input');
                }
                $message['input'] = $decodedPair->input;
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
                }, static fn(array $out): null => emit($out));
                break;
            case 'stop':
                exit(0);
            default:
                throw new RuntimeException('unknown harness message');
        }
    } catch (Throwable $error) {
        fwrite(STDERR, 'reference adapter: ' . $error->getMessage() . "\n");
        exit(2);
    }
}

/** @param array<string,mixed> $message */
function emit(array $message): void
{
    echo json_encode($message, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR) . "\n";
    flush();
}

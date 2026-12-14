<?php

declare(strict_types=1);

namespace AgenTools\Tests\Schema;

use AgenTools\Decider\{AttemptState, Decider, DecisionError, PolicySnapshot, RunEvent, RunPhase, RunState};
use AgenTools\Schema\{Canonicalizer, CanonProfile, HashProfileVerifier, Legacy202609Canonicalizer};
use PHPUnit\Framework\TestCase;

final class CanonF1GoldenTest extends TestCase
{
    private const string CURRENT = 'rfc8785-v1';

    public function testTwentyFrozenVectors(): void
    {
        $path = getenv('AGENTOOLS_F1_VECTORS') ?: (glob(getenv('HOME')
            . '/projects/*/plans/MASTER-PLAN/examples/golden-vectors/canon-2026-09-vs-v1.vectors.json')[0] ?? '');
        self::assertFileExists($path);
        $fixture = json_decode(file_get_contents($path), false, 513, JSON_THROW_ON_ERROR);
        $verifier = new HashProfileVerifier();
        self::assertSame($fixture->hash_domain_v1, HashProfileVerifier::HASH_DOMAIN_V1);
        $ids = [];
        foreach ($fixture->value_vectors as $row) {
            $ids[] = $row->id;
            $value = $row->input;
            $current = (new Canonicalizer())->canonicalize($value);
            $legacy = (new Legacy202609Canonicalizer())->canonicalize($value);
            self::assertSame($row->expected_jcs_v1, $current, $row->id);
            self::assertSame($row->expected_jcs_2026_09, $legacy, $row->id);
            self::assertSame($row->differs_between_profiles, $legacy !== $current);
            $hash = $verifier->hashV1('t', 'canon', $value);
            $bytes = '{"domain":"canon","hash_domain":"' . $fixture->hash_domain_v1 . '","payload":' . $current . ',"tenant_id":"t"}';
            self::assertSame('sha-256:' . hash('sha256', $bytes), $hash);
            $old = 'sha-256:' . hash('sha256', '{"domain":"canon","payload":' . $legacy . ',"revision":"platform/v1","tenant_id":"t"}');
            self::assertNotSame($old, $hash);
            self::assertSame(CanonProfile::Rfc8785V1, $verifier->verifyStored($row->id, CanonProfile::Rfc8785V1, $hash, 't', 'canon', $value));
            self::assertSame(CanonProfile::Legacy202609Escaped, $verifier->verifyStored($row->id, CanonProfile::Legacy202609Escaped, $old, 't', 'canon', $value));
        }
        foreach ($fixture->number_and_rejection_vectors as $row) {
            $ids[] = $row->id;
            try {
                if (isset($row->stored_profile)) {
                    $verifier->verifyStored($row->id, CanonProfile::from($row->stored_profile),
                        $verifier->hashV1('t', 'canon', $row->input), 't', 'canon', $row->input);
                    self::fail($row->id);
                }
                $result = $verifier->canonicalizeJson($row->raw_json);
                self::assertNull($row->expect_error, $row->id);
                self::assertSame($row->expected_jcs_v1, $result, $row->id);
            } catch (\DomainException|\InvalidArgumentException $error) {
                self::assertSame($row->expect_error, $error->getMessage(), $row->id);
            }
        }
        self::assertSame(array_map(static fn (int $i) => sprintf('JCS-%02d', $i), range(1, 20)), $ids);
    }

    public function testStrictBoundaries(): void
    {
        $verifier = new HashProfileVerifier();
        $deep = str_repeat('[', 512) . '0' . str_repeat(']', 512);
        self::assertSame($deep, $verifier->canonicalizeJson($deep));
        self::assertSame('[1e-7,0.000001,100000000000000000000,1e+21,5e-324]',
            $verifier->canonicalizeJson('[1e-7,1e-6,1e20,1e21,5e-324]'));
        foreach ([
            '[' . $deep . ']' => 'maximum_depth_exceeded',
            '{"x":0,"\u0078":1}' => 'duplicate_object_key',
            '"\udc00"' => 'invalid_unicode_surrogate',
            '[18446744073709551616]' => 'unsafe_integer_range',
        ] as $raw => $expected) {
            try {
                $verifier->canonicalizeJson($raw);
                self::fail($expected);
            } catch (\InvalidArgumentException $e) {
                self::assertSame($expected, $e->getMessage());
            }
        }
    }

    public function testSchemaLinterRejectsNonPortablePatterns(): void
    {
        $process = proc_open(['python3', dirname(__DIR__, 3) . '/tools/lint_portable_schemas.py', '/dev/stdin'],
            [['pipe', 'r'], ['pipe', 'w'], ['pipe', 'w']], $pipes);
        self::assertIsResource($process);
        $patterns = ['(?=x)', '(?!x)', '(?<=x)', '(?<!x)', '(x)\1', '(?>x)'];
        fwrite($pipes[0], json_encode([
            '$schema' => 'https://json-schema.org/draft/2020-12/schema',
            'allOf' => array_map(static fn ($regex) => ['pattern' => $regex], $patterns),
        ], JSON_THROW_ON_ERROR));
        fclose($pipes[0]);
        $errors = stream_get_contents($pipes[2]);
        self::assertSame(1, proc_close($process), $errors);
        self::assertSame(count($patterns), substr_count($errors, 'non-portable regex'), $errors);
    }

    public function testRawReceiptsAndPinnedProfiles(): void
    {
        $v = new HashProfileVerifier();
        $untagged = CanonProfile::Legacy202609Untagged;
        foreach (['[]', '{}', '{"0":1}'] as $raw) {
            $input = json_decode($raw);
            $hash = 'sha-256:' . hash('sha256', $raw);
            self::assertSame($untagged, $v->verifyStored($raw, $untagged, $hash, 't', 'canon', $input, $raw));
            try {
                $v->verifyStored($raw, $untagged, $hash, 't', 'canon', $input);
                self::fail('ambiguous container');
            } catch (\DomainException $e) {
                self::assertSame('RECONCILIATION_REQUIRED', $e->getMessage());
            }
        }
        $obj = (object) ['a' => 1];
        $new = $v->hashV1('t', 'canon', $obj);
        $old = 'sha-256:' . hash('sha256', '{"domain":"canon","payload":{"a":1},"revision":"platform/v1","tenant_id":"t"}');
        self::assertSame(self::CURRENT, $v->verifyStored('pin', $untagged, $new, 't', 'canon', $obj)->value);
        foreach ([$untagged, CanonProfile::Rfc8785V1] as $profile) {
            try {
                $v->verifyStored('pin', $profile, $old, 't', 'canon', $obj);
                self::fail('profile downgrade');
            } catch (\DomainException $e) {
                self::assertSame('HASH_MISMATCH', $e->getMessage());
            }
        }
    }

    public function testLeaseLossMatrix(): void
    {
        $p = new PolicySnapshot('p', ['policy', 'billing'], 4, false);
        foreach (['read_only', 'keyed', 'non_idempotent'] as $class) {
            $fence = new AttemptState('fenced', ['attempt_id' => 'old', 'epoch' => 1, 'kind' => 'tool',
                'idem_class' => $class, 'idem_key' => 'key', 'request_hash' => 'hash']);
            $s = new RunState('turn', new RunPhase('running', ['step' => 1]), 3, 1, 'p', 0, false, $fence, []);
            $event = new RunEvent('lease_acquired', ['epoch' => 2]);
            $d = Decider::decide($s, $event, $p, 0);
            self::assertSame('fenced', $s->active_attempt->state);
            self::assertSame('unknown', $d->next_state->active_attempt->state);
            self::assertSame('LeaseLost', $d->next_state->active_attempt->data['cause']);
            if ($class === 'non_idempotent') {
                self::assertSame([], $d->intents);
                self::assertSame('suspended', $d->next_state->phase->phase);
                self::assertSame('reconciliation', $d->next_state->phase->data['reason']);
                self::assertSame('query', Decider::decide($s, $event, $p, 0, queryable: true)->intents[0]->intent);
            } else {
                self::assertSame('dispatch', $d->intents[0]->intent);
                self::assertSame($class === 'read_only' ? 'att_7c501a2d5b7c41dee2efd25a29' : 'old', $d->intents[0]->data['attempt_id']);
            }
            try {
                Decider::decide($d->next_state, new RunEvent('lease_acquired', ['epoch' => 1]), $p, 0);
                self::fail('stale epoch accepted');
            } catch (DecisionError $e) {
                self::assertSame('stale_epoch', $e->errorCode);
            }
        }
    }

    public function testPaidRecoveryRequiresNewBudget(): void
    {
        $p = new PolicySnapshot('p', ['policy'], 4, true);
        $s = new RunState('turn', new RunPhase('running', ['step' => 1]), 3, 1, 'p', 0, true, null, []);
        $old = Decider::decide($s, new RunEvent('context_compiled', ['context_hash' => 'body']), $p, 0)->next_state;
        $lost = Decider::decide($old, new RunEvent('lease_acquired', ['epoch' => 2]), $p, 0);
        self::assertSame('reserve_budget', $lost->intents[0]->intent);
        try {
            Decider::fenceRetry($lost->next_state, $old->active_attempt, $p, 0);
            self::fail('unbudgeted retry');
        } catch (DecisionError $e) {
            self::assertSame('budget_not_reserved', $e->errorCode);
        }
        $paid = Decider::decide($lost->next_state, new RunEvent('budget_reserved', ['reservation_ref' => 'r']), $p, 0);
        $retry = Decider::fenceRetry($paid->next_state, $old->active_attempt, $p, 0);
        self::assertSame('body', $retry->next_state->active_attempt->data['request_hash']);
        self::assertSame(2, $retry->next_state->active_attempt->data['epoch']);
        self::assertSame('att_7c501a2d5b7c41dee2efd25a29', $retry->intents[0]->data['attempt_id']);
        $settled = new RunEvent('effect_settled', ['attempt_id' => $retry->intents[0]->data['attempt_id'],
            'epoch' => 2, 'outcome' => ['status' => 'succeeded', 'receipt_hash' => 'result']]);
        self::assertSame('settled', Decider::decide($retry->next_state, $settled, $p, 0)->next_state->active_attempt->state);
    }

    public function testGuardsAndReplay(): void
    {
        $s = new RunState('turn', new RunPhase('running', ['step' => 1]), 3, 1, 'p', 0, false, null, []);
        $p = new PolicySnapshot('p', ['policy', 'billing'], 4, false);
        $guard = static fn (string $g) => new RunEvent('guard_evaluated', ['guard' => $g, 'passed' => true]);
        $first = Decider::decide($s, $guard('policy'), $p, 0);
        self::assertSame([], $first->intents);
        $json = static fn ($value) => (new Canonicalizer())->canonicalizeJson(json_encode($value, JSON_THROW_ON_ERROR));
        self::assertSame($json($first), $json(Decider::decide($s, $guard('policy'), $p, 0)));
        self::assertSame('{"active_attempt":null,"budget_reserved":false,"epoch":1,"guards_passed":["policy"],"history_cursor":0,"phase":{"phase":"running","step":1},"policy_hash":"p","turn_id":"turn","version":4}', $json($first->next_state));
        $last = Decider::decide($first->next_state, $guard('billing'), $p, 0);
        self::assertCount(1, $last->intents);
        self::assertSame('publish', $last->intents[0]->intent);
        self::assertSame('dlv_ee582a50016dbafb64393fd70a', $last->intents[0]->data['delivery_id']);
        $this->expectException(DecisionError::class);
        Decider::decide($last->next_state, $guard('billing'), $p, 0);
    }

    public function testAdapterRejectsGoldenMutants(): void
    {
        $process = proc_open([PHP_BINARY, dirname(__DIR__, 2) . '/conformance/adapter.php'],
            [['pipe', 'r'], ['pipe', 'w'], ['pipe', 'w']], $pipes);
        self::assertIsResource($process);
        $send = static fn (array $msg) => fwrite($pipes[0], json_encode($msg, JSON_THROW_ON_ERROR) . "\n");
        $send(['type' => 'start', 'harness_protocol_version' => '1.1', 'spec_rev' => 'v1']);
        $send(['type' => 'config']);
        $input = (object) ['b' => "a\u{2028}b", 'a' => (object) []];
        $bytes = (new Canonicalizer())->canonicalize($input);
        $cases = ["{\"b\":\"a\u{2028}b\",\"a\":{}}", '{"a":{},"b":"a\u2028b"}', $bytes . "\n\n", $bytes . "\r\n"];
        foreach ($cases as $i => $golden) {
            $send(['type' => 'golden_pair', 'vector_id' => "v$i", 'input' => $input, 'golden' => $golden]);
            $send(['type' => 'run', 'vector_id' => "v$i", 'vector' => (object) []]);
        }
        $send(['type' => 'stop']);
        fclose($pipes[0]);
        $lines = explode("\n", rtrim(stream_get_contents($pipes[1]), "\n"));
        $err = stream_get_contents($pipes[2]);
        self::assertSame(0, proc_close($process), $err);
        self::assertCount(5, $lines);
        foreach ($cases as $i => $golden) {
            $out = json_decode($lines[$i + 1], false, 512, JSON_THROW_ON_ERROR);
            self::assertSame($bytes, $out->canonical);
            self::assertSame($i === 3 ? 'completed' : 'failed', $out->outcome);
        }
    }
}

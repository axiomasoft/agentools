<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Ports\VoicePluginPort;
use InvalidArgumentException;
use JsonException;
use Normalizer;
use Opis\JsonSchema\Errors\ValidationError;
use Opis\JsonSchema\Parsers\SchemaParser;
use Opis\JsonSchema\Resolvers\SchemaResolver;
use Opis\JsonSchema\SchemaLoader;
use Opis\JsonSchema\Validator;
use RuntimeException;

/**
 * Pure PHP HTTP client implementing the universal `voice/1` Loqum OCI plugin contract (D15-D17).
 * Zero school-specific fields, zero automatic HTTP retries, zero redirects.
 */
final class LoqumVoiceClient implements VoicePluginPort
{
    private const string SCHEMA_URI = 'https://axiomasoft.dev/schemas/loqum/voice-v1-contract.schema.json';

    private const array KNOWN_CLOSURE_REASONS = [
        'source_revoked',
        'response_superseded',
        'session_closed',
        'consent_withdrawn',
        'media_reset',
        'stream_timeout',
        'reaped',
        'superseded',
    ];

    private const array FORBIDDEN_PRODUCT_KEYS = [
        'school_id',
        'school_uuid',
        'grade',
        'class_id',
        'student_id',
        'teacher_id',
        'parent_id',
    ];

    private readonly string $baseOrigin;
    private readonly string $basePath;
    private ?Validator $validator = null;

    public function __construct(
        string $origin,
        private readonly string $jwt,
        private readonly int $timeoutMs = 30000,
    ) {
        $parts = parse_url($origin);
        $scheme = is_array($parts) ? strtolower((string) ($parts['scheme'] ?? '')) : '';
        $host = is_array($parts) ? (string) ($parts['host'] ?? '') : '';
        if (
            !is_array($parts)
            || !in_array($scheme, ['http', 'https'], true)
            || $host === ''
            || isset($parts['query'])
            || isset($parts['fragment'])
            || $this->jwt === ''
            || $this->timeoutMs < 1
        ) {
            throw new InvalidArgumentException('invalid voice/1 origin or credentials');
        }

        $port = isset($parts['port']) ? ':' . (string) $parts['port'] : '';
        $this->baseOrigin = "{$scheme}://{$host}{$port}";
        $this->basePath = rtrim((string) ($parts['path'] ?? ''), '/');
    }

    /**
     * @return array<string, mixed>
     */
    public function capabilities(): array
    {
        $result = $this->request('GET', ['capabilities']);
        $this->validateDefinition('CapabilitiesResponse', $result);

        return $result;
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function openSession(array $request): array
    {
        $this->assertNoProductFields($request);
        $host = $request['host'] ?? null;
        $sessionRef = is_array($host) ? ($host['session_ref'] ?? null) : null;
        $digest = $request['host_capabilities_digest'] ?? null;
        if (
            !is_string($sessionRef)
            || $sessionRef === ''
            || !is_string($digest)
            || preg_match('~^sha-256:[0-9a-f]{64}$~D', $digest) !== 1
        ) {
            throw new InvalidArgumentException('invalid voice/1 session');
        }

        return $this->request('POST', ['sessions'], body: $request);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function findSessionByRef(string $sessionRef): ?array
    {
        return $this->request('GET', ['sessions', 'by-ref', $sessionRef], allowNotFound: true);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function openUtterance(string $sessionId, string $inputKey, array $request): array
    {
        $this->assertNoProductFields($request);
        $this->validateDefinition('UtteranceOpenRequest', $request);

        return $this->request('PUT', ['sessions', $sessionId, 'voice', 'utterances', $inputKey], body: $request);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function finalizeUtterance(string $sessionId, string $inputKey, array $request): array
    {
        $this->assertNoProductFields($request);
        $this->validateDefinition('UtteranceFinalizeRequest', $request);

        $segments = $request['segments'] ?? null;
        if (!is_array($segments) || !array_is_list($segments)) {
            throw new InvalidArgumentException('invalid voice/1 segments');
        }

        $normalized = [];
        foreach ($segments as $index => $segment) {
            if (!is_array($segment) || ($segment['position'] ?? null) !== $index || !is_string($segment['text'] ?? null)) {
                throw new InvalidArgumentException('invalid voice/1 position');
            }
            $text = $segment['text'];
            if (class_exists(Normalizer::class)) {
                $nfc = Normalizer::normalize($text, Normalizer::FORM_C);
                if (!is_string($nfc)) {
                    throw new InvalidArgumentException('invalid voice/1 text');
                }
                $text = $nfc;
            }
            $segment['text'] = $text;
            $normalized[] = $segment;
        }
        $request['segments'] = $normalized;

        return $this->request(
            'POST',
            ['sessions', $sessionId, 'voice', 'utterances', $inputKey, 'finalize'],
            body: $request,
        );
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function speak(string $sessionId, array $request): array
    {
        $this->assertNoProductFields($request);
        $this->validateDefinition('SpeakRequest', $request);

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'speak'], body: $request);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function findSpeak(string $sessionId, string $speakKey): ?array
    {
        return $this->request('GET', ['sessions', $sessionId, 'voice', 'speak', $speakKey], allowNotFound: true);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function interrupt(string $sessionId, array $request): array
    {
        $this->assertNoProductFields($request);
        if (
            !is_int($request['generation_epoch'] ?? null)
            || $request['generation_epoch'] < 1
            || !is_int($request['media_epoch'] ?? null)
            || $request['media_epoch'] < 1
            || !is_string($request['reason'] ?? null)
            || $request['reason'] === ''
        ) {
            throw new InvalidArgumentException('invalid voice/1 interrupt');
        }

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'interrupt'], body: $request);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function acknowledgeInteractiveCommand(string $sessionId, array $request): array
    {
        $this->assertNoProductFields($request);
        $this->validateDefinition('InteractiveAckRequest', $request);

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'interactive', 'ack'], body: $request);
    }

    /**
     * @return array<string, mixed>
     */
    public function pullEvents(string $sessionId, int $afterSeq): array
    {
        if ($afterSeq < 0) {
            throw new InvalidArgumentException('invalid voice/1 after_seq');
        }
        $batch = $this->request('GET', ['sessions', $sessionId, 'events'], ['after_seq' => (string) $afterSeq]);

        /** @var array<string, mixed> $normalized */
        $normalized = $this->normalizeClosures($batch);

        return $normalized;
    }

    /**
     * @return array<string, mixed>
     */
    public function closeSession(string $sessionId, string $reason): array
    {
        if ($reason === '') {
            throw new InvalidArgumentException('invalid voice/1 close reason');
        }

        return $this->request('POST', ['sessions', $sessionId, 'close'], body: ['reason' => $reason]);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function readUsageReceipt(string $sessionId, string $attemptRef): ?array
    {
        if ($attemptRef === '') {
            throw new InvalidArgumentException('invalid voice/1 attempt_ref');
        }
        $receipt = $this->request(
            'GET',
            ['sessions', $sessionId, 'usage'],
            ['attempt' => $attemptRef],
            allowNotFound: true,
        );
        if ($receipt !== null) {
            $this->validateDefinition('UsageReceipt', $receipt);
        }

        return $receipt;
    }

    /**
     * @param 'GET'|'POST'|'PUT' $method
     * @param list<string> $segments
     * @param array<string, string> $query
     * @param array<string, mixed>|null $body
     * @return ($allowNotFound is true ? array<string, mixed>|null : array<string, mixed>)
     */
    private function request(
        string $method,
        array $segments,
        array $query = [],
        ?array $body = null,
        bool $allowNotFound = false,
    ): ?array {
        $encodedSegments = [];
        foreach ($segments as $segment) {
            if ($segment === '' || $segment === '.' || $segment === '..' || str_contains($segment, "\0") || mb_strlen($segment, 'UTF-8') > 256) {
                throw new InvalidArgumentException('invalid voice/1 identifier');
            }
            $encodedSegments[] = rawurlencode($segment);
        }

        $url = $this->baseOrigin . $this->basePath . '/v1/' . implode('/', $encodedSegments);
        if ($query !== []) {
            $url .= '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986);
        }

        $headers = [
            'Authorization: Bearer ' . $this->jwt,
            'Accept: application/json',
            'Expect:',
        ];

        $ch = curl_init($url);
        $options = [
            CURLOPT_CUSTOMREQUEST => $method,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_MAXREDIRS => 0,
            CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_1_1,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_FAILONERROR => false,
            CURLOPT_TIMEOUT_MS => $this->timeoutMs,
            CURLOPT_CONNECTTIMEOUT_MS => min($this->timeoutMs, 5000),
        ];

        if ($body !== null) {
            $jsonBody = json_encode($body, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
            $headers[] = 'Content-Type: application/json';
            $options[CURLOPT_POSTFIELDS] = $jsonBody;
        }
        $options[CURLOPT_HTTPHEADER] = $headers;
        curl_setopt_array($ch, $options);

        $raw = curl_exec($ch);
        $errno = curl_errno($ch);
        $error = curl_error($ch);
        $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
        curl_close($ch);

        if ($errno !== 0 || !is_string($raw)) {
            throw new RuntimeException("Loqum transport error ({$errno}): {$error}");
        }

        if ($allowNotFound && $status === 404) {
            return null;
        }

        if ($status < 200 || $status >= 300) {
            throw new RuntimeException("Loqum gateway error {$status}: {$raw}", $status);
        }

        if ($status === 204 || $raw === '') {
            return [];
        }

        try {
            $decoded = json_decode($raw, true, 512, JSON_THROW_ON_ERROR);
        } catch (JsonException $e) {
            throw new RuntimeException('invalid voice/1 response json', previous: $e);
        }

        if (!is_array($decoded)) {
            throw new RuntimeException('invalid voice/1 response payload');
        }

        /** @var array<string, mixed> $decoded */
        return $decoded;
    }

    /**
     * @param array<string, mixed> $payload
     */
    private function validateDefinition(string $definition, array $payload): void
    {
        $validator = $this->schemaValidator();
        $json = json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        $data = json_decode($json, false, 512, JSON_THROW_ON_ERROR);
        $result = $validator->validate($data, self::SCHEMA_URI . '#/$defs/' . $definition);
        if (!$result->hasError()) {
            return;
        }

        $error = $result->error();
        $leaf = $error instanceof ValidationError ? $this->leafError($error) : null;
        $detail = $leaf instanceof ValidationError
            ? sprintf('/%s (%s): %s', implode('/', $leaf->data()->fullPath()), $leaf->keyword(), $leaf->message())
            : $definition;

        throw new InvalidArgumentException("invalid voice/1 {$definition}: {$detail}");
    }

    private function leafError(ValidationError $error): ValidationError
    {
        $first = $error->subErrors()[0] ?? null;

        return $first instanceof ValidationError ? $this->leafError($first) : $error;
    }

    private function schemaValidator(): Validator
    {
        if ($this->validator !== null) {
            return $this->validator;
        }

        $schema = json_decode(self::CONTRACT_SCHEMA_JSON, false, 64, JSON_THROW_ON_ERROR);
        $resolver = new SchemaResolver();
        $resolver->registerRaw($schema);
        $this->validator = new Validator(new SchemaLoader(new SchemaParser(), $resolver, true));

        return $this->validator;
    }

    /**
     * @param array<mixed> $data
     */
    private function assertNoProductFields(array $data): void
    {
        foreach ($data as $key => $value) {
            if (is_string($key) && in_array($key, self::FORBIDDEN_PRODUCT_KEYS, true)) {
                throw new InvalidArgumentException("forbidden product field: {$key}");
            }
            if (is_array($value)) {
                $this->assertNoProductFields($value);
            }
        }
    }

    private function normalizeClosures(mixed $value): mixed
    {
        if (!is_array($value)) {
            return $value;
        }

        $out = [];
        foreach ($value as $key => $item) {
            if (
                in_array($key, ['close_reason', 'closure_reason'], true)
                && is_string($item)
                && !in_array($item, self::KNOWN_CLOSURE_REASONS, true)
            ) {
                $out[$key] = 'terminal_unknown';
            } else {
                $out[$key] = $this->normalizeClosures($item);
            }
        }

        return $out;
    }

    private const string CONTRACT_SCHEMA_JSON = <<<'JSON'
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://axiomasoft.dev/schemas/loqum/voice-v1-contract.schema.json",
  "title": "Loqum Universal OCI Plugin Contract voice/1",
  "description": "Canonical request/response/event definitions for voice/1 (D15-D17). Zero school-specific fields. Portable regex subset only.",
  "$defs": {
    "Identifier": {
      "type": "string",
      "minLength": 1,
      "maxLength": 256
    },
    "Sha256Digest": {
      "type": "string",
      "pattern": "^sha-256:[0-9a-f]{64}$"
    },
    "CapabilitiesResponse": {
      "type": "object",
      "additionalProperties": false,
      "required": ["contract", "capabilities_digest", "gateway_version", "features", "closure_reasons"],
      "properties": {
        "contract": { "const": "voice-capabilities/1" },
        "capabilities_digest": { "$ref": "#/$defs/Sha256Digest" },
        "gateway_version": { "type": "string", "minLength": 1, "maxLength": 64 },
        "features": {
          "type": "object",
          "additionalProperties": false,
          "required": ["dictation", "live_audio", "playout_receipts", "interactive_ack", "recording", "usage_receipt"],
          "properties": {
            "dictation": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "live_audio": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "playout_receipts": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "interactive_ack": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "recording": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "usage_receipt": { "type": "string", "enum": ["ready", "degraded", "disabled"] }
          }
        },
        "closure_reasons": {
          "type": "array",
          "minItems": 1,
          "uniqueItems": true,
          "items": {
            "type": "string",
            "pattern": "^[a-z][a-z0-9_]{1,63}$"
          }
        }
      }
    },
    "AudioEvidence": {
      "oneOf": [
        {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "ref", "sha256"],
          "properties": {
            "kind": { "const": "artifact_sha256" },
            "ref": { "$ref": "#/$defs/Identifier" },
            "sha256": { "$ref": "#/$defs/Sha256Digest" }
          }
        },
        {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "reason"],
          "properties": {
            "kind": { "const": "not_retained" },
            "reason": { "type": "string", "enum": ["no_recording_consent", "policy"] }
          }
        }
      ]
    },
    "UtteranceOpenRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["mode", "binding_key", "media_epoch", "auth_revision", "context_revision", "open_deadline_at"],
      "properties": {
        "mode": { "type": "string", "enum": ["voice_memo", "live_stream"] },
        "binding_key": { "$ref": "#/$defs/Identifier" },
        "participant_track": { "type": ["string", "null"], "maxLength": 128 },
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "auth_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "context_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "open_deadline_at": { "type": "string", "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$" },
        "audio_evidence": {
          "oneOf": [{ "type": "null" }, { "$ref": "#/$defs/AudioEvidence" }]
        }
      }
    },
    "UtteranceSegment": {
      "type": "object",
      "additionalProperties": false,
      "required": ["segment_id", "position", "text", "start_ms", "end_ms"],
      "properties": {
        "segment_id": { "$ref": "#/$defs/Identifier" },
        "position": { "type": "integer", "minimum": 0, "maximum": 255 },
        "text": { "type": "string", "minLength": 1, "maxLength": 4096 },
        "start_ms": { "type": "integer", "minimum": 0, "maximum": 3600000 },
        "end_ms": { "type": "integer", "minimum": 1, "maximum": 3600000 }
      }
    },
    "UtteranceFinalizeRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["media_epoch", "auth_revision", "context_revision", "audio_evidence", "segments"],
      "properties": {
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "auth_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "context_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "audio_evidence": { "$ref": "#/$defs/AudioEvidence" },
        "segments": {
          "type": "array",
          "minItems": 1,
          "maxItems": 256,
          "items": { "$ref": "#/$defs/UtteranceSegment" }
        }
      }
    },
    "SpeakRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": [
        "binding_key",
        "speak_key",
        "host_generation_ref",
        "media_epoch",
        "response_ref",
        "response_version",
        "response_hash",
        "display_text",
        "spoken_text"
      ],
      "properties": {
        "binding_key": { "$ref": "#/$defs/Identifier" },
        "speak_key": { "$ref": "#/$defs/Identifier" },
        "host_generation_ref": { "$ref": "#/$defs/Identifier" },
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "response_ref": { "$ref": "#/$defs/Identifier" },
        "response_version": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "response_hash": { "$ref": "#/$defs/Sha256Digest" },
        "display_text": { "type": "string", "minLength": 1, "maxLength": 65536 },
        "spoken_text": { "type": "string", "minLength": 1, "maxLength": 65536 },
        "word_timing_map_ref": { "type": ["string", "null"], "maxLength": 256 }
      }
    },
    "InteractiveAckRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["command_id", "command_revision", "generation_epoch", "observed_through_seq", "ack_key", "participant_identity", "status"],
      "properties": {
        "command_id": { "$ref": "#/$defs/Identifier" },
        "command_revision": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "generation_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "observed_through_seq": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "ack_key": { "$ref": "#/$defs/Identifier" },
        "participant_identity": { "$ref": "#/$defs/Identifier" },
        "status": { "type": "string", "enum": ["applied", "skipped", "expired", "revoked_locally"] }
      }
    },
    "UsageReceipt": {
      "type": "object",
      "additionalProperties": false,
      "required": ["receipt_id", "attempt_ref", "status", "revision", "audio_input_ms", "audio_output_ms", "stt_chars", "tts_chars"],
      "properties": {
        "receipt_id": { "$ref": "#/$defs/Identifier" },
        "attempt_ref": { "$ref": "#/$defs/Identifier" },
        "status": { "type": "string", "enum": ["provisional", "final"] },
        "revision": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "adjusts_receipt_id": { "type": ["string", "null"], "maxLength": 256 },
        "audio_input_ms": { "type": "integer", "minimum": 0, "maximum": 86400000 },
        "audio_output_ms": { "type": "integer", "minimum": 0, "maximum": 86400000 },
        "stt_chars": { "type": "integer", "minimum": 0, "maximum": 10000000 },
        "tts_chars": { "type": "integer", "minimum": 0, "maximum": 10000000 }
      }
    }
  }
}
JSON;
}

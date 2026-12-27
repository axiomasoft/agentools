<?php

declare(strict_types=1);

namespace AgenTools\Bot\Voice;

use InvalidArgumentException;
use Opis\JsonSchema\Errors\ValidationError;
use Opis\JsonSchema\Parsers\SchemaParser;
use Opis\JsonSchema\Resolvers\SchemaResolver;
use Opis\JsonSchema\SchemaLoader;
use Opis\JsonSchema\Validator;
use RuntimeException;

/**
 * Loads and caches the externalized voice/1 JSON Schema and provides
 * depth-bounded product-field and closure-reason guards.
 */
final class VoiceSchemaValidator
{
    public const string SCHEMA_URI = 'https://axiomasoft.dev/schemas/loqum/voice-v1-contract.schema.json';
    private const int MAX_TRAVERSAL_DEPTH = 64;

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

    private ?Validator $validator = null;
    private readonly string $schemaPath;

    public function __construct(?string $schemaPath = null)
    {
        $this->schemaPath = $schemaPath ?? dirname(__DIR__, 2) . '/resources/voice-v1-contract.schema.json';
    }

    /**
     * @param array<string, mixed> $payload
     */
    public function validateDefinition(string $definition, array $payload): void
    {
        $validator = $this->validator();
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

    /**
     * @param array<mixed> $data
     */
    public function assertNoProductFields(array $data): void
    {
        /** @var list<array{node: array<mixed>, depth: int}> $stack */
        $stack = [['node' => $data, 'depth' => 0]];
        while ($stack !== []) {
            $item = array_pop($stack);
            if ($item['depth'] > self::MAX_TRAVERSAL_DEPTH) {
                throw new InvalidArgumentException('voice/1 payload depth exceeded');
            }
            foreach ($item['node'] as $key => $value) {
                if (is_string($key) && in_array($key, self::FORBIDDEN_PRODUCT_KEYS, true)) {
                    throw new InvalidArgumentException("forbidden product field: {$key}");
                }
                if (is_array($value)) {
                    $stack[] = ['node' => $value, 'depth' => $item['depth'] + 1];
                }
            }
        }
    }

    public function normalizeClosures(mixed $value, int $depth = 0): mixed
    {
        if ($depth > self::MAX_TRAVERSAL_DEPTH) {
            throw new RuntimeException('voice/1 response depth exceeded');
        }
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
                $out[$key] = $this->normalizeClosures($item, $depth + 1);
            }
        }

        return $out;
    }

    private function validator(): Validator
    {
        if ($this->validator !== null) {
            return $this->validator;
        }

        $raw = @file_get_contents($this->schemaPath);
        if (!is_string($raw) || $raw === '') {
            throw new RuntimeException("Unable to load voice/1 contract schema: {$this->schemaPath}");
        }
        $schema = json_decode($raw, false, 64, JSON_THROW_ON_ERROR);
        if (!is_object($schema) && !is_bool($schema) && !is_string($schema)) {
            throw new RuntimeException('Invalid voice/1 contract schema root');
        }
        $resolver = new SchemaResolver();
        $resolver->registerRaw($schema);
        $this->validator = new Validator(new SchemaLoader(new SchemaParser(), $resolver, true));

        return $this->validator;
    }

    private function leafError(ValidationError $error): ValidationError
    {
        $first = $error->subErrors()[0] ?? null;

        return $first instanceof ValidationError ? $this->leafError($first) : $error;
    }
}

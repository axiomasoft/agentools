<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Schema\CanonicalizationException;
use AgenTools\Schema\HashProfileVerifier;
use AgenTools\Schema\JsonObjectNameValidator;
use InvalidArgumentException;
use JsonException;
use stdClass;

/**
 * Validated, portable declaration conforming to `agentools.bot_spec.v1`.
 */
final readonly class BotSpec
{
    public const string SCHEMA_VERSION = 'agentools.bot_spec.v1';
    private const int MAX_INT = 9007199254740991;

    private const array REQUIRED_KEYS = [
        'schema_version',
        'bot',
        'revision',
        'locale',
        'instructions_ref',
        'tools',
        'model',
        'history',
        'limits',
        'output',
    ];

    private const array ALLOWED_KEYS = [
        'schema_version',
        'bot',
        'revision',
        'locale',
        'instructions_ref',
        'tools',
        'model',
        'history',
        'voice_plugin',
        'limits',
        'guards',
        'output',
    ];

    private const array LIMIT_RANGES = [
        'model_calls' => [1, 32],
        'tool_calls' => [0, 64],
        'max_steps' => [1, 64],
        'max_wall_ms' => [1000, 300000],
        'max_context_tokens' => [256, 200000],
        'reserved_output_tokens' => [64, 32768],
    ];

    private const array LIMIT_DEFAULTS = [
        'max_steps' => 4,
        'max_wall_ms' => 30000,
        'max_context_tokens' => 8192,
        'reserved_output_tokens' => 1024,
    ];

    private const array HISTORY_MODES = ['local', 'chatom', 'host_custom'];
    private const array GUARD_NAMES = ['policy', 'socratic', 'billing', 'source_visibility'];
    private const array OUTPUT_TYPES = ['text', 'source_ref', 'structured_card', 'voice_plan'];

    /**
     * @param list<string> $tools
     * @param array{
     *   model_calls: int,
     *   tool_calls: int,
     *   max_steps: int,
     *   max_wall_ms: int,
     *   max_context_tokens: int,
     *   reserved_output_tokens: int
     * } $limits
     * @param list<string> $guards
     * @param list<string> $output
     */
    private function __construct(
        public string $schemaVersion,
        public string $bot,
        public int $revision,
        public string $locale,
        public string $instructionsRef,
        public array $tools,
        public string $model,
        public string $history,
        public ?string $voicePlugin,
        public array $limits,
        public array $guards,
        public array $output,
    ) {
    }

    public static function fromFile(string $path): self
    {
        if (!is_file($path) || !is_readable($path)) {
            throw new InvalidArgumentException("Cannot read BotSpec file: {$path}");
        }
        $contents = file_get_contents($path);
        if (!is_string($contents)) {
            throw new InvalidArgumentException("Cannot read BotSpec file: {$path}");
        }

        return self::fromJson($contents);
    }

    public static function fromJson(string $json): self
    {
        try {
            (new JsonObjectNameValidator($json))->assertValid();
            $decoded = json_decode($json, false, 64, JSON_THROW_ON_ERROR);
        } catch (CanonicalizationException|JsonException $e) {
            throw new InvalidArgumentException('invalid_bot_spec_json: ' . $e->getMessage(), previous: $e);
        }

        if (!$decoded instanceof stdClass) {
            throw new InvalidArgumentException('invalid_bot_spec_type');
        }

        /** @var array<string, mixed> $data */
        $data = self::objectToArray($decoded);

        return self::fromArray($data);
    }

    /**
     * @param array<string, mixed> $data
     */
    public static function fromArray(array $data): self
    {
        $unknown = array_diff(array_keys($data), self::ALLOWED_KEYS);
        if ($unknown !== []) {
            throw new InvalidArgumentException('unknown_bot_spec_fields: ' . implode(', ', $unknown));
        }
        foreach (self::REQUIRED_KEYS as $key) {
            if (!array_key_exists($key, $data)) {
                throw new InvalidArgumentException("missing_bot_spec_field: {$key}");
            }
        }

        $schemaVersion = $data['schema_version'];
        if ($schemaVersion !== self::SCHEMA_VERSION) {
            throw new InvalidArgumentException('invalid_schema_version');
        }

        $bot = self::assertPattern($data['bot'], '~^[a-z][a-z0-9_-]{0,63}$~D', 'bot');
        $revision = self::assertIntRange($data['revision'], 1, self::MAX_INT, 'revision');
        $locale = self::assertPattern($data['locale'], '~^[a-z]{2}(-[A-Z]{2})?$~D', 'locale');
        $instructionsRef = self::assertPattern($data['instructions_ref'], '~^[a-zA-Z0-9._:/-]{1,128}$~D', 'instructions_ref');

        $tools = self::assertUniqueStringList(
            $data['tools'],
            'tools',
            128,
            static fn (mixed $item): string => self::assertPattern(
                $item,
                '~^[a-z][a-z0-9]*([._][a-z0-9]+)+$~D',
                'tools',
            ),
            minLen: 3,
            maxLen: 64,
        );

        $model = self::assertPattern($data['model'], '~^[a-z0-9][a-z0-9._:/-]{0,127}$~D', 'model');

        $history = $data['history'];
        if (!is_string($history) || !in_array($history, self::HISTORY_MODES, true)) {
            throw new InvalidArgumentException('invalid_history');
        }

        $voicePlugin = $data['voice_plugin'] ?? null;
        if ($voicePlugin !== null) {
            $voicePlugin = self::assertPattern($voicePlugin, '~^voice\.[a-z][a-z0-9_-]{0,47}$~D', 'voice_plugin');
        }

        $limits = self::validateLimits($data['limits']);

        $guardsRaw = $data['guards'] ?? [];
        $guards = self::assertUniqueStringList(
            $guardsRaw,
            'guards',
            count(self::GUARD_NAMES),
            static function (mixed $item): string {
                if (!is_string($item) || !in_array($item, self::GUARD_NAMES, true)) {
                    throw new InvalidArgumentException('invalid_guards');
                }
                return $item;
            },
        );

        $output = self::assertUniqueStringList(
            $data['output'],
            'output',
            count(self::OUTPUT_TYPES),
            static function (mixed $item): string {
                if (!is_string($item) || !in_array($item, self::OUTPUT_TYPES, true)) {
                    throw new InvalidArgumentException('invalid_output');
                }
                return $item;
            },
            minItems: 1,
        );

        return new self(
            schemaVersion: $schemaVersion,
            bot: $bot,
            revision: $revision,
            locale: $locale,
            instructionsRef: $instructionsRef,
            tools: $tools,
            model: $model,
            history: $history,
            voicePlugin: $voicePlugin,
            limits: $limits,
            guards: $guards,
            output: $output,
        );
    }

    public function withModel(string $model): self
    {
        $data = $this->toArray();
        $data['model'] = $model;

        return self::fromArray($data);
    }

    /**
     * @return array{
     *   schema_version: string,
     *   bot: string,
     *   revision: int,
     *   locale: string,
     *   instructions_ref: string,
     *   tools: list<string>,
     *   model: string,
     *   history: string,
     *   voice_plugin: ?string,
     *   limits: array{
     *     model_calls: int,
     *     tool_calls: int,
     *     max_steps: int,
     *     max_wall_ms: int,
     *     max_context_tokens: int,
     *     reserved_output_tokens: int
     *   },
     *   guards: list<string>,
     *   output: list<string>
     * }
     */
    public function toArray(): array
    {
        return [
            'schema_version' => $this->schemaVersion,
            'bot' => $this->bot,
            'revision' => $this->revision,
            'locale' => $this->locale,
            'instructions_ref' => $this->instructionsRef,
            'tools' => $this->tools,
            'model' => $this->model,
            'history' => $this->history,
            'voice_plugin' => $this->voicePlugin,
            'limits' => $this->limits,
            'guards' => $this->guards,
            'output' => $this->output,
        ];
    }

    public function policyHash(string $tenantId = 'local'): string
    {
        return (new HashProfileVerifier())->hashV1($tenantId, 'bot.policy', $this->toArray());
    }

    /**
     * @return array{
     *   model_calls: int,
     *   tool_calls: int,
     *   max_steps: int,
     *   max_wall_ms: int,
     *   max_context_tokens: int,
     *   reserved_output_tokens: int
     * }
     */
    private static function validateLimits(mixed $raw): array
    {
        if (!is_array($raw) || array_is_list($raw)) {
            throw new InvalidArgumentException('invalid_limits');
        }
        $allowed = array_keys(self::LIMIT_RANGES);
        $unknown = array_diff(array_keys($raw), $allowed);
        if ($unknown !== []) {
            throw new InvalidArgumentException('unknown_limits_fields: ' . implode(', ', $unknown));
        }
        foreach (['model_calls', 'tool_calls'] as $required) {
            if (!array_key_exists($required, $raw)) {
                throw new InvalidArgumentException("missing_limit: {$required}");
            }
        }

        $validated = [];
        foreach (self::LIMIT_RANGES as $key => [$min, $max]) {
            $value = array_key_exists($key, $raw)
                ? $raw[$key]
                : (self::LIMIT_DEFAULTS[$key] ?? throw new InvalidArgumentException("missing_limit: {$key}"));
            $validated[$key] = self::assertIntRange($value, $min, $max, "limits.{$key}");
        }

        /** @var array{model_calls: int, tool_calls: int, max_steps: int, max_wall_ms: int, max_context_tokens: int, reserved_output_tokens: int} $validated */
        return $validated;
    }

    private static function assertPattern(mixed $value, string $pattern, string $field): string
    {
        if (!is_string($value) || preg_match($pattern, $value) !== 1) {
            throw new InvalidArgumentException("invalid_{$field}");
        }

        return $value;
    }

    private static function assertIntRange(mixed $value, int $min, int $max, string $field): int
    {
        if (!is_int($value) || $value < $min || $value > $max) {
            throw new InvalidArgumentException("invalid_{$field}");
        }

        return $value;
    }

    /**
     * @param callable(mixed): string $itemValidator
     * @return list<string>
     */
    private static function assertUniqueStringList(
        mixed $raw,
        string $field,
        int $maxItems,
        callable $itemValidator,
        int $minItems = 0,
        ?int $minLen = null,
        ?int $maxLen = null,
    ): array {
        if (!is_array($raw) || !array_is_list($raw)) {
            throw new InvalidArgumentException("invalid_{$field}");
        }
        $count = count($raw);
        if ($count < $minItems || $count > $maxItems) {
            throw new InvalidArgumentException("invalid_{$field}");
        }
        $items = [];
        foreach ($raw as $item) {
            $str = $itemValidator($item);
            $len = strlen($str);
            if (($minLen !== null && $len < $minLen) || ($maxLen !== null && $len > $maxLen)) {
                throw new InvalidArgumentException("invalid_{$field}");
            }
            $items[] = $str;
        }
        if (count(array_unique($items)) !== $count) {
            throw new InvalidArgumentException("duplicate_{$field}");
        }

        return $items;
    }

    private static function objectToArray(mixed $value): mixed
    {
        if ($value instanceof stdClass) {
            $result = [];
            foreach (get_object_vars($value) as $k => $v) {
                $result[(string) $k] = self::objectToArray($v);
            }
            return $result;
        }
        if (is_array($value)) {
            return array_map(self::objectToArray(...), $value);
        }

        return $value;
    }
}

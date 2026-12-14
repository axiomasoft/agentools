<?php

declare(strict_types=1);

namespace AgenTools\Ports;

use InvalidArgumentException;

/** Static capabilities only. The host still authorizes each operation. */
final readonly class PluginManifest
{
    private const array PATTERNS = [
        'id' => '~^[a-z][a-z0-9_-]{1,31}\.[a-z][a-z0-9_-]{1,47}$~D',
        'version' => '~^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[a-zA-Z0-9.-]+)?$~D',
        'contract' => '~^[a-z][a-z0-9_-]{1,31}/[1-9][0-9]*$~D',
    ];
    private const array VALUES = [
        'schema_version' => ['agentools.plugin_manifest.v1'],
        'execution_boundary' => ['in_process', 'oci_http_sidecar'],
        'scope' => ['installation', 'tenant', 'conversation', 'session'],
        'on_missing' => ['fail_closed', 'history_unavailable', 'voice_unavailable', 'retrieval_fallback_exact'],
    ];
    private const array LISTS = [
        'provides' => '~^[a-z][a-z0-9_]{1,63}$~D',
        'requires' => '~^[a-z][a-z0-9_.-]{1,63}$~D',
        'optional' => '~^[a-z][a-z0-9_.-]{1,63}$~D',
    ];

    public string $id;
    public string $contract;
    /** @var list<string> */
    public array $requires;
    /** @var list<string> */
    public array $provides;

    /** @param array<string, mixed> $data Decoded agentools.plugin_manifest.v1 */
    public function __construct(public array $data)
    {
        $fields = self::PATTERNS + self::VALUES + self::LISTS;
        if (array_diff_key($data, $fields + ['oci_image_digest' => null]) || array_diff_key($fields, $data)) {
            throw new InvalidArgumentException('invalid_manifest_fields');
        }
        $strings = [];
        foreach (self::PATTERNS as $key => $pattern) {
            $strings[$key] = self::checkString($data[$key], $pattern, $key);
        }
        foreach (self::VALUES as $key => $allowed) {
            if (!in_array($data[$key], $allowed, true)) {
                throw new InvalidArgumentException("invalid_manifest_$key");
            }
        }
        if (isset($data['oci_image_digest'])) {
            self::checkString($data['oci_image_digest'], '~^sha256:[0-9a-f]{64}$~D', 'oci_image_digest');
        }
        $lists = [];
        foreach (self::LISTS as $key => $pattern) {
            $items = $data[$key];
            if (!is_array($items) || !array_is_list($items) || ($key === 'provides' && $items === [])) {
                throw new InvalidArgumentException("invalid_manifest_$key");
            }
            $list = [];
            foreach ($items as $item) {
                $list[] = self::checkString($item, $pattern, $key);
            }
            if (count(array_unique($list)) !== count($list)) {
                throw new InvalidArgumentException("invalid_manifest_$key");
            }
            $lists[$key] = $list;
        }
        $this->id = $strings['id'];
        $this->contract = $strings['contract'];
        $this->requires = $lists['requires'];
        $this->provides = $lists['provides'];
    }

    private static function checkString(mixed $value, string $pattern, string $key): string
    {
        if (!is_string($value) || preg_match($pattern, $value) !== 1) {
            throw new InvalidArgumentException("invalid_manifest_$key");
        }

        return $value;
    }
}

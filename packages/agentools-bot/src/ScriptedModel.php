<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Ports\ModelPort;

/**
 * Deterministic local demo model matching Rust `agentools-runtime::ScriptedModel`.
 */
final class ScriptedModel implements ModelPort
{
    public function isScripted(): bool
    {
        return true;
    }

    /**
     * @param array<string, mixed> $request
     * @return array{
     *   status: 'completed'|'refused_before_send'|'uncertain_after_send',
     *   parts?: list<array<string, mixed>>,
     *   finish_reason?: string,
     *   provider_ref?: ?string,
     *   usage?: array<string, int|string>|null,
     *   error_code?: string,
     *   cause?: string
     * }
     */
    public function invokeOnce(array $request): array
    {
        $parts = [
            ['type' => 'text', 'text' => '1/2 = 3/6 and 1/3 = 2/6. Which is larger?'],
        ];

        $messages = $request['messages'] ?? null;
        if (is_array($messages)) {
            foreach ($messages as $message) {
                if (
                    is_array($message)
                    && ($message['role'] ?? null) === 'tool'
                    && ($message['name'] ?? null) === 'example.lookup'
                    && is_array($message['content'] ?? null)
                    && isset($message['content']['ref'])
                ) {
                    $parts[] = ['type' => 'source_ref', 'ref' => $message['content']['ref']];
                    break;
                }
            }
        }

        return [
            'status' => 'completed',
            'parts' => $parts,
            'finish_reason' => 'stop',
            'provider_ref' => 'demo.fixed',
            'usage' => null,
        ];
    }
}

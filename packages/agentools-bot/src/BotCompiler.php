<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Ports\HistorySource;
use AgenTools\Ports\ModelPort;
use AgenTools\Ports\VoicePluginPort;
use DomainException;

/**
 * Validates BotSpec against host-registered ports and limits before accepting any message.
 */
final class BotCompiler
{
    /**
     * @param array<string, callable(string): mixed> $toolRegistry
     * @param array<string, ModelPort> $modelRegistry
     */
    public static function compile(
        BotSpec $spec,
        array $toolRegistry,
        array $modelRegistry,
        ?HistorySource $historyPort = null,
        ?VoicePluginPort $voicePort = null,
    ): CompiledBotSpec {
        $toolCount = count($spec->tools);
        if (
            $toolCount > $spec->limits['tool_calls']
            || $toolCount >= $spec->limits['max_steps']
            || $spec->limits['reserved_output_tokens'] >= $spec->limits['max_context_tokens']
        ) {
            throw new DomainException('invalid_limits');
        }

        if ($spec->guards !== []) {
            throw new DomainException('missing_host_port: guards');
        }

        if ($spec->history !== 'local') {
            throw new DomainException('missing_host_port: history');
        }

        if ($historyPort !== null) {
            throw new DomainException('unexpected_host_port: history');
        }

        if ($spec->voicePlugin !== null && $voicePort === null) {
            throw new DomainException('voice_unavailable');
        }

        $boundTools = [];
        foreach ($spec->tools as $toolName) {
            if (!array_key_exists($toolName, $toolRegistry)) {
                throw new DomainException("missing_tool: {$toolName}");
            }
            $boundTools[$toolName] = $toolRegistry[$toolName];
        }

        $model = $modelRegistry[$spec->model] ?? null;
        if (!$model instanceof ModelPort) {
            throw new DomainException("missing_model: {$spec->model}");
        }

        $isScripted = $model instanceof ScriptedModel;
        if ($isScripted && $spec->model !== 'demo.fixed') {
            throw new DomainException('invalid_scripted_binding');
        }

        return new CompiledBotSpec(
            spec: $spec,
            policyHash: $spec->policyHash('local'),
            tools: $boundTools,
            model: $model,
            historySource: $historyPort,
            voicePort: $voicePort,
            scripted: $isScripted,
        );
    }
}

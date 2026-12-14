<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Ports\HistorySource;
use AgenTools\Ports\ModelPort;
use AgenTools\Ports\VoicePluginPort;

/**
 * Immutable compiled bot specification with host-verified ports bound before admission.
 */
final readonly class CompiledBotSpec
{
    /**
     * @param array<string, callable(string): mixed> $tools
     */
    public function __construct(
        public BotSpec $spec,
        public string $policyHash,
        public array $tools,
        public ModelPort $model,
        public ?HistorySource $historySource,
        public ?VoicePluginPort $voicePort,
        public bool $scripted,
    ) {
    }
}

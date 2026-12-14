<?php

declare(strict_types=1);

namespace AgenTools\Ports;

use DomainException;

/** The only construction path validates the complete graph before exposing providers. */
final readonly class PluginRegistry
{
    /** @param array<string, PluginManifest> $providers */
    private function __construct(private array $providers, public bool $voice_enabled)
    {
    }

    /**
     * @param iterable<PluginManifest> $manifests
     * @param array<string, string> $selection Explicit BotSpec contract => plugin ID choices.
     */
    public static function validateAndSeal(iterable $manifests, array $selection = []): self
    {
        $plugins = $candidates = [];
        foreach ($manifests as $plugin) {
            if (isset($plugins[$plugin->id])) {
                throw new DomainException('duplicate_plugin_id');
            }
            if (!str_ends_with($plugin->contract, '/1')) {
                throw new DomainException('unsupported_contract_major');
            }
            $plugins[$plugin->id] = $plugin;
            $candidates[$plugin->contract][$plugin->id] = $plugin;
        }

        $providers = [];
        foreach ($selection as $contract => $id) {
            if (!isset($candidates[$contract][$id])) {
                if ($contract === 'voice/1') {
                    unset($candidates[$contract]);
                    continue;
                }
                throw new DomainException($contract === 'history/1' ? 'history_unavailable' : 'missing_provider');
            }
            $providers[$contract] = $candidates[$contract][$id];
        }
        foreach ($candidates as $contract => $choices) {
            if (isset($providers[$contract])) {
                continue;
            }
            if (count($choices) !== 1) {
                throw new DomainException('provider_conflict');
            }
            $providers[$contract] = reset($choices);
        }
        if (!isset($providers['history/1'])) {
            throw new DomainException('history_unavailable');
        }

        $dependencies = [];
        foreach ($providers as $plugin) {
            $dependencies[$plugin->id] = $plugin;
            foreach ($plugin->provides as $capability) {
                $dependencies[$capability] = isset($dependencies[$capability]) ? false : $plugin;
            }
        }
        $visited = [];
        foreach ($providers as $plugin) {
            self::visit($plugin, $dependencies, $visited);
        }

        return new self($providers, isset($providers['voice/1']));
    }

    /**
     * @param array<string, PluginManifest|false> $dependencies
     * @param array<string, bool> $visited False while visiting, true once fully resolved.
     */
    private static function visit(PluginManifest $plugin, array $dependencies, array &$visited): void
    {
        if (isset($visited[$plugin->id])) {
            if (!$visited[$plugin->id]) {
                throw new DomainException('requires_cycle');
            }
            return;
        }

        $visited[$plugin->id] = false;
        foreach ($plugin->requires as $key) {
            $dependency = $dependencies[$key] ?? throw new DomainException('missing_dependency');
            if ($dependency === false) {
                throw new DomainException('provider_conflict');
            }
            self::visit($dependency, $dependencies, $visited);
        }
        $visited[$plugin->id] = true;
    }

    public function provider(string $contract): ?PluginManifest
    {
        return $this->providers[$contract] ?? null;
    }

    public function voiceStatus(): string
    {
        return $this->voice_enabled ? 'available' : 'voice_unavailable';
    }
}

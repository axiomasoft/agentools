<?php

declare(strict_types=1);

namespace AgenTools\Tests\Ports;

use AgenTools\Ports\BudgetPort;
use AgenTools\Ports\HistorySource;
use AgenTools\Ports\ModelPort;
use AgenTools\Ports\PluginManifest;
use AgenTools\Ports\PluginRegistry;
use AgenTools\Ports\VoicePluginPort;
use AgenTools\TestKit\HistorySourceContractTest;
use DomainException;
use InvalidArgumentException;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ReflectionClass;

final class PluginRegistryTest extends TestCase
{
    /** @param list<string> $requires */
    private static function manifest(string $id = 'history.local', string $contract = 'history/1', array $requires = []): PluginManifest
    {
        $voice = str_starts_with($contract, 'voice/');

        return new PluginManifest([
            'schema_version' => 'agentools.plugin_manifest.v1',
            'id' => $id,
            'version' => '1.0.0',
            'contract' => $contract,
            'execution_boundary' => $voice ? 'oci_http_sidecar' : 'in_process',
            'provides' => [$voice ? 'speak' : 'read_history'],
            'requires' => $requires,
            'optional' => [],
            'scope' => 'conversation',
            'on_missing' => $voice ? 'voice_unavailable' : 'history_unavailable',
        ]);
    }

    public function testTwoHistoryProvidersBlockStartupWithoutExplicitSelection(): void
    {
        $external = self::manifest('history.chatom');
        $plugins = [self::manifest(), $external];
        $chosen = PluginRegistry::validateAndSeal($plugins, ['history/1' => 'history.chatom']);
        self::assertSame($external, $chosen->provider('history/1'));

        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('provider_conflict');
        PluginRegistry::validateAndSeal($plugins);
    }

    public function testMissingVoiceLeavesTextAvailable(): void
    {
        $history = self::manifest();
        foreach ([[], ['voice/1' => 'voice.loqum']] as $selection) {
            $registry = PluginRegistry::validateAndSeal([$history], $selection);
            self::assertSame($history, $registry->provider('history/1'));
            self::assertFalse($registry->voice_enabled);
            self::assertSame('voice_unavailable', $registry->voiceStatus());
            self::assertNull($registry->provider('voice/1'));
        }
    }

    public function testMissingSelectedHistoryCannotFallBackToLocal(): void
    {
        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('history_unavailable');
        PluginRegistry::validateAndSeal([self::manifest()], ['history/1' => 'history.chatom']);
    }

    public function testVoiceMajorIsCheckedBeforeOpeningASession(): void
    {
        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('unsupported_contract_major');
        PluginRegistry::validateAndSeal([self::manifest(), self::manifest('voice.loqum', 'voice/2')]);
    }

    public function testDuplicatePluginIdIsRejected(): void
    {
        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('duplicate_plugin_id');
        PluginRegistry::validateAndSeal([self::manifest(), self::manifest()]);
    }

    public function testCapabilitiesResolveAndCyclesAreRejected(): void
    {
        $voice = self::manifest('voice.loqum', 'voice/1', ['read_history']);
        $registry = PluginRegistry::validateAndSeal([self::manifest(), $voice]);
        self::assertTrue($registry->voice_enabled);
        self::assertSame($voice, $registry->provider('voice/1'));

        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('requires_cycle');
        PluginRegistry::validateAndSeal([self::manifest(requires: ['voice.loqum']), $voice]);
    }

    public function testMissingRequiredProviderStopsStartup(): void
    {
        $this->expectException(DomainException::class);
        $this->expectExceptionMessage('missing_dependency');
        PluginRegistry::validateAndSeal([self::manifest(requires: ['missing.plugin'])]);
    }

    /** @return iterable<array{string, mixed}> */
    public static function invalidFields(): iterable
    {
        yield ['extra', 'undeclared'];
        yield ['schema_version', 'unknown'];
        yield ['oci_image_digest', 'sha256:abcd'];
        yield ['version', '01.2.3'];
        yield ['provides', []];
        yield ['requires', ['history.local', 'history.local']];
        yield ['optional', [123]];
        yield ['scope', 'global'];
        yield ['execution_boundary', 'native'];
        yield ['on_missing', 'ignore'];
    }

    #[DataProvider('invalidFields')]
    public function testInvalidManifestIsRejected(string $field, mixed $value): void
    {
        $this->expectException(InvalidArgumentException::class);
        new PluginManifest(array_replace(self::manifest()->data, [$field => $value]));
    }

    public function testContractsLoadWithoutAdapters(): void
    {
        self::assertCount(12, get_class_methods(VoicePluginPort::class));
        self::assertSame(['invokeOnce'], get_class_methods(ModelPort::class));
        self::assertTrue(interface_exists(HistorySource::class));
        self::assertTrue(interface_exists(BudgetPort::class));
        $contract = new ReflectionClass(HistorySourceContractTest::class);
        self::assertTrue($contract->isAbstract());
        self::assertTrue($contract->isSubclassOf(TestCase::class));
    }
}

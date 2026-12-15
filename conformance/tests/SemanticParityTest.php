<?php

declare(strict_types=1);

namespace AgenTools\Conformance\Tests;

use AgenTools\Conformance\SemanticParity;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

final class SemanticParityTest extends TestCase
{
    public function testNormativeManifestMatchesSdkProfiles(): void
    {
        $root = dirname(__DIR__, 2);

        $manifest = json_decode(
            (string) file_get_contents($root . '/spec/v1/semantic-manifest.json'),
            true,
            flags: JSON_THROW_ON_ERROR,
        );
        $normative = [
            'schema_version' => 'semantic-profile/v1',
            'spec_revision' => 'v1',
        ];
        foreach (SemanticParity::FAMILIES as $family) {
            $normative[$family] = $manifest[$family];
        }
        // The profile scripts read fixtures relative to the working directory, so
        // run them from the repository root regardless of where PHPUnit started.
        $inRoot = 'cd ' . escapeshellarg($root) . ' && ';
        $phpJson = shell_exec(
            $inRoot . 'php ' . escapeshellarg($root . '/php/conformance/semantic_profile.php')
        );
        self::assertIsString($phpJson);
        $php = json_decode($phpJson, true, flags: JSON_THROW_ON_ERROR);
        $dartJson = shell_exec(
            $inRoot . 'dart run ' . escapeshellarg($root . '/dart/agentools/conformance/semantic_profile.dart')
        );
        self::assertIsString($dartJson);
        $dart = json_decode($dartJson, true, flags: JSON_THROW_ON_ERROR);

        self::assertFalse(SemanticParity::failed(SemanticParity::compareProfiles($normative, $php)));
        self::assertFalse(SemanticParity::failed(SemanticParity::compareProfiles($normative, $dart)));
        self::assertFalse(SemanticParity::failed(SemanticParity::compareProfiles($php, $dart)));
    }
}

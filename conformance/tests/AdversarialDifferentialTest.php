<?php

declare(strict_types=1);

namespace AgenTools\Conformance\Tests;

use PHPUnit\Framework\TestCase;

final class AdversarialDifferentialTest extends TestCase
{
    public function testCorpusReceiptIsGreen(): void
    {
        $root = dirname(__DIR__, 2);
        $receipt = $root . '/verification/artifacts/property-fuzz.json';
        exec('python3 ' . escapeshellarg($root . '/tools/adversarial_corpus.py') . ' run 2>&1', $output, $status);
        self::assertSame(0, $status, implode("\n", $output));
        self::assertFileExists($receipt);
        $report = json_decode((string) file_get_contents($receipt), true, flags: JSON_THROW_ON_ERROR);
        self::assertSame('green', $report['verdict']);
        self::assertSame([], $report['failed']);
    }
}

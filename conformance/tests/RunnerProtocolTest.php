<?php

declare(strict_types=1);

namespace AgenTools\Conformance\Tests;

use AgenTools\Conformance\ProtocolViolation;
use AgenTools\Conformance\Runner;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

final class RunnerProtocolTest extends TestCase
{
    public function testOracleSafeRunAndAllRunnerOwnedProbeKinds(): void
    {
        $report = (new Runner())->run($this->options('probe.php'));

        self::assertSame('1.1', $report['harness_protocol_version']);
        self::assertSame(['total' => 1, 'pass' => 1, 'fail' => 0, 'warn' => 0, 'not-testable' => 0, 'baseline-expected' => 0], $report['summary']);
        self::assertSame([], $report['vectors'][0]['mismatches']);
    }

    #[DataProvider('forbiddenResultFields')]
    public function testResultOwnedProbeFactsAreProtocolViolations(string $field): void
    {
        $this->expectException(ProtocolViolation::class);
        $this->expectExceptionMessage($field);
        (new Runner())->run($this->options('result-owned.php', ['FORBIDDEN_FIELD' => $field]));
    }

    public function testHungAdapterIsTerminatedAndReportedAsFailure(): void
    {
        $pidFile = tempnam(sys_get_temp_dir(), 'hang-pid-');
        self::assertIsString($pidFile);
        try {
            $options = $this->options('hang.php', ['HANG_PID_FILE' => $pidFile]);
            $options['timeout'] = 0.5;
            $started = microtime(true);
            $report = (new Runner())->run($options);
            $elapsed = microtime(true) - $started;

            self::assertLessThan(10.0, $elapsed, 'runner waited for the hung adapter');
            self::assertSame(1, $report['summary']['fail']);
            self::assertStringContainsString('тайм-аут', $report['vectors'][0]['mismatches'][0]['detail'] ?? json_encode($report['vectors'][0], JSON_UNESCAPED_UNICODE));
            $pid = (int) file_get_contents($pidFile);
            self::assertGreaterThan(0, $pid);
            self::assertFalse(posix_getpgid($pid), 'adapter process is still alive');
        } finally {
            putenv('HANG_PID_FILE');
            unlink($pidFile);
        }
    }

    public function testAdapterThatExitsAfterItsLastReplyStillDeliversTheReply(): void
    {
        $report = (new Runner())->run($this->options('reply-and-exit.php'));

        self::assertSame('fixture/exit', $report['adapter']['sdk']);
        self::assertSame(1, $report['summary']['fail']);
    }

    #[DataProvider('shutdownFailures')]
    public function testShutdownFailureIsReportedAfterAllVectorsPass(string $mode, string $reason): void
    {
        $options = $this->options('probe.php');
        $options['adapter'][] = $mode;
        $report = (new Runner())->run($options);

        self::assertSame(1, $report['summary']['pass']);
        self::assertStringContainsString($reason, $report['adapter_error'] ?? '');
    }

    public static function shutdownFailures(): array
    {
        return [['exit-error', 'status 17'], ['hang-on-stop', 'shutdown timed out']];
    }

    public static function forbiddenResultFields(): array
    {
        return [['tool_calls'], ['observations']];
    }

    /** @param array<string,string> $environment */
    private function options(string $adapter, array $environment = []): array
    {
        foreach ($environment as $name => $value) {
            putenv("{$name}={$value}");
        }
        return [
            'adapter' => [PHP_BINARY, __DIR__ . '/fixtures/adapters/' . $adapter],
            'vectors' => __DIR__ . '/fixtures/probe-corpus',
            'spec_rev' => 'v1',
            'level' => null,
            'filter' => null,
            'rules' => null,
            'timeout' => 1.0,
        ];
    }
}

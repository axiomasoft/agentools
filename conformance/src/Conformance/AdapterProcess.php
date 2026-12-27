<?php

declare(strict_types=1);

namespace AgenTools\Conformance;

use RuntimeException;

/** Runs one adapter with stdin and stdout reserved for the protocol. */
final class AdapterProcess
{
    private $process;
    /** @var array<int, resource> */
    private array $pipes = [];
    private string $stderr = '';
    private string $stdout = '';
    private bool $stopped = false;
    private ?int $group = null;

    /** @param list<string> $command */
    public function __construct(array $command, private readonly float $timeout = 5.0)
    {
        // A separate session lets the runner stop helpers spawned by the adapter.
        $setsid = self::findExecutable('setsid');
        $isolate = function_exists('posix_kill') && $setsid !== null;
        if ($isolate) {
            array_unshift($command, $setsid, '--');
        }
        $this->process = proc_open($command, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $this->pipes);
        if (!is_resource($this->process)) {
            throw new RuntimeException('не удалось запустить адаптер');
        }
        if ($isolate) {
            $this->group = proc_get_status($this->process)['pid'];
        }
        stream_set_blocking($this->pipes[0], false);
        stream_set_blocking($this->pipes[1], false);
        stream_set_blocking($this->pipes[2], false);
    }

    /** @param array<string,mixed> $message */
    public function send(array $message): void
    {
        $encoded = json_encode($message, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
        $this->sendRaw($encoded);
    }

    /** Send a raw JSON line verbatim (e.g., to preserve duplicate keys for negative tests). */
    public function sendRaw(string $rawJsonLine): void
    {
        $encoded = str_ends_with($rawJsonLine, "\n") ? $rawJsonLine : $rawJsonLine . "\n";
        $offset = 0;
        $deadline = microtime(true) + $this->timeout;
        while ($offset < strlen($encoded)) {
            $remaining = $deadline - microtime(true);
            $read = $except = null;
            $write = [$this->pipes[0]];
            if ($remaining <= 0 || stream_select($read, $write, $except, (int) $remaining,
                (int) (($remaining - (int) $remaining) * 1_000_000)) !== 1) {
                throw new SutFailure('adapter input timed out');
            }
            $written = @fwrite($this->pipes[0], substr($encoded, $offset, 8192));
            if ($written === false || $written === 0) {
                throw new SutFailure('adapter closed stdin' . $this->stderrSuffix());
            }
            $offset += $written;
        }
    }

    /** @return array<string,mixed> */
    public function receive(float $timeout): array
    {
        $deadline = microtime(true) + $timeout;
        while (microtime(true) < $deadline) {
            if (str_contains($this->stdout, "\n")) {
                return $this->popMessage();
            }
            $remaining = max(0, $deadline - microtime(true));
            $seconds = (int) $remaining;
            $micros = (int) (($remaining - $seconds) * 1_000_000);
            $read = [$this->pipes[1], $this->pipes[2]];
            $write = null;
            $except = null;
            $ready = stream_select($read, $write, $except, $seconds, $micros);
            if ($ready === false) {
                throw new RuntimeException('не удалось читать stdout/stderr адаптера');
            }
            foreach ($read as $stream) {
                $chunk = stream_get_contents($stream);
                if ($stream === $this->pipes[2]) {
                    $this->stderr .= $chunk;
                } else {
                    $this->stdout .= $chunk;
                }
            }
            $status = proc_get_status($this->process);
            if (!$status['running']) {
                // The adapter may have written its last reply and exited between
                // two reads: take what is left in the pipes before declaring failure.
                $this->stdout .= (string) stream_get_contents($this->pipes[1]);
                $this->stderr .= (string) stream_get_contents($this->pipes[2]);
                if (str_contains($this->stdout, "\n")) {
                    return $this->popMessage();
                }
                throw new SutFailure('адаптер завершился до ответа' . $this->stderrSuffix());
            }
        }
        throw new SutFailure('тайм-аут ответа адаптера' . $this->stderrSuffix());
    }

    /** @return array<string,mixed> */
    private function popMessage(): array
    {
        $newline = (int) strpos($this->stdout, "\n");
        $line = substr($this->stdout, 0, $newline);
        $this->stdout = substr($this->stdout, $newline + 1);
        try {
            $decoded = json_decode($line, true, 514, JSON_THROW_ON_ERROR);
        } catch (\JsonException $e) {
            throw new ProtocolViolation('stdout адаптера содержит невалидный JSON: ' . $e->getMessage());
        }
        if (!is_array($decoded)) {
            throw new ProtocolViolation('stdout адаптера содержит не объект JSON');
        }
        return $decoded;
    }

    /** Reap the adapter and report failure to exit cleanly. */
    public function stop(float $grace = 2.0): ?string
    {
        if ($this->stopped) {
            return null;
        }
        $this->stopped = true;
        fclose($this->pipes[0]);
        $deadline = microtime(true) + $grace;
        do {
            $this->stderr .= (string) stream_get_contents($this->pipes[2]);
            stream_get_contents($this->pipes[1]);
            $status = proc_get_status($this->process);
            if (!$status['running'] || microtime(true) >= $deadline) {
                break;
            }
            usleep(10_000);
        } while (true);

        $timedOut = $status['running'];
        if ($timedOut || ($this->group !== null && posix_kill(-$this->group, 0))) {
            $this->signal(15);
            usleep(200_000);
            $this->signal(9);
        }
        $this->stderr .= (string) stream_get_contents($this->pipes[2]);
        fclose($this->pipes[1]);
        fclose($this->pipes[2]);
        $code = proc_close($this->process);
        if ($timedOut) {
            return 'adapter shutdown timed out' . $this->stderrSuffix();
        }
        $code = $status['exitcode'] >= 0 ? $status['exitcode'] : $code;
        return $code === 0 ? null : "adapter exited with status {$code}" . $this->stderrSuffix();
    }

    private function signal(int $signal): void
    {
        if (($this->group === null || !posix_kill(-$this->group, $signal)) && proc_get_status($this->process)['running']) {
            proc_terminate($this->process, $signal);
        }
    }

    public function stderr(): string
    {
        return $this->stderr;
    }

    private function stderrSuffix(): string
    {
        return $this->stderr === '' ? '' : '; stderr: ' . trim($this->stderr);
    }

    private static function findExecutable(string $name): ?string
    {
        foreach (['/usr/bin/' . $name, '/bin/' . $name] as $candidate) {
            if (is_executable($candidate)) {
                return $candidate;
            }
        }
        $pathEnv = getenv('PATH');
        if (!is_string($pathEnv) || $pathEnv === '') {
            return null;
        }
        foreach (explode(PATH_SEPARATOR, $pathEnv) as $dir) {
            if ($dir === '') {
                continue;
            }
            $candidate = rtrim($dir, DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR . $name;
            if (is_executable($candidate)) {
                return $candidate;
            }
        }
        return null;
    }
}

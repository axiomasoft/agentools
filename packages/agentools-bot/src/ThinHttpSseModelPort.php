<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Bot\Http\EndpointSecurityPolicy;
use AgenTools\Bot\Support\JsonObjectNormalizer;
use AgenTools\Ports\ModelPort;
use JsonException;
use stdClass;

/**
 * C4 thin HTTP + SSE ModelPort over libcurl with ZERO automatic retries or redirects.
 */
final class ThinHttpSseModelPort implements ModelPort
{
    private const int MAX_BYTES = 8 * 1024 * 1024;
    private const int MAX_LINE_BYTES = 512 * 1024;

    private readonly string $endpoint;
    private readonly bool $allowHttp;

    public function __construct(
        string $endpoint,
        bool $allowInsecureLoopback = false,
        ?EndpointSecurityPolicy $policy = null,
    ) {
        $security = $policy ?? new EndpointSecurityPolicy(allowInsecureLoopback: $allowInsecureLoopback);
        $this->endpoint = $security->validateEndpoint($endpoint, 'model endpoint');
        $this->allowHttp = str_starts_with(strtolower($this->endpoint), 'http://');
    }

    /**
     * Execute EXACTLY ONE physical HTTP POST request with ZERO retries.
     *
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
        $limits = is_array($request['limits'] ?? null) ? $request['limits'] : [];
        $rawTtfb = $limits['ttfb_ms'] ?? 5000;
        $rawTotal = $limits['total_ms'] ?? 30000;
        $ttfbMs = max(1, is_int($rawTtfb) ? $rawTtfb : (is_numeric($rawTtfb) ? (int) $rawTtfb : 5000));
        $totalMs = max(1, is_int($rawTotal) ? $rawTotal : (is_numeric($rawTotal) ? (int) $rawTotal : 30000));

        if (($request['request_hash'] ?? null) === '') {
            unset($request['request_hash']);
        }
        $payload = json_encode($request, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);

        $ch = curl_init($this->endpoint);
        $mh = curl_multi_init();

        $firstResponseByte = false;
        $statusCode = 0;
        /** @var array<string, mixed>|null $earlyOutcome */
        $earlyOutcome = null;
        /** @var array<string, mixed>|null $completedOutcome */
        $completedOutcome = null;
        $abortCause = null;
        $timedOutCause = null;

        $lineBuf = '';
        $prevCr = false;
        /** @var list<string> $dataLines */
        $dataLines = [];
        /** @var list<array<string, mixed>> $parts */
        $parts = [];
        $providerRef = '';
        /** @var array<string, int|string>|null $usage */
        $usage = null;
        $totalBytes = 0;

        $processLine = static function (string $line) use (
            &$dataLines,
            &$parts,
            &$providerRef,
            &$usage,
            &$completedOutcome,
            &$abortCause,
        ): bool {
            if (!mb_check_encoding($line, 'UTF-8')) {
                $abortCause = 'invalid_utf8';
                return false;
            }
            if (str_starts_with($line, 'data:')) {
                $rest = substr($line, 5);
                $dataLines[] = str_starts_with($rest, ' ') ? substr($rest, 1) : $rest;
            }
            if ($line !== '' || $dataLines === []) {
                return true;
            }
            $data = implode("\n", $dataLines);
            $dataLines = [];

            if ($data === '[DONE]') {
                $finishReason = 'stop';
            } else {
                try {
                    $event = json_decode($data, false, 64, JSON_THROW_ON_ERROR);
                } catch (JsonException) {
                    $abortCause = 'invalid_json';
                    return false;
                }
                if (!$event instanceof stdClass || property_exists($event, 'error')) {
                    $abortCause = 'invalid_event';
                    return false;
                }
                if (isset($event->parts) && is_array($event->parts)) {
                    foreach ($event->parts as $part) {
                        $parts[] = self::normalizePart($part);
                    }
                }
                if (property_exists($event, 'delta')) {
                    $parts[] = self::normalizePart($event->delta);
                }
                if (isset($event->provider_ref) && is_string($event->provider_ref)) {
                    $providerRef = $event->provider_ref;
                }
                if (isset($event->usage) && $event->usage instanceof stdClass) {
                    $usage = self::normalizeUsage($event->usage);
                }
                if (!isset($event->finish_reason) || !is_string($event->finish_reason)) {
                    return true;
                }
                $finishReason = $event->finish_reason;
            }

            if ($parts === []) {
                $abortCause = 'empty_response';
                return false;
            }

            $completedOutcome = [
                'status' => 'completed',
                'parts' => $parts,
                'finish_reason' => $finishReason,
                'provider_ref' => $providerRef,
                'usage' => $usage,
            ];

            return false;
        };

        $headerFn = static function ($handle, string $header) use (&$firstResponseByte, &$statusCode, &$earlyOutcome): int {
            $firstResponseByte = true;
            $len = strlen($header);
            if (preg_match('~^HTTP/\S+\s+(\d{3})~', $header, $matches) === 1) {
                $statusCode = (int) $matches[1];
                return $len;
            }
            if (trim($header) === '' && $statusCode > 0) {
                if ($statusCode === 429) {
                    $earlyOutcome = ['status' => 'refused_before_send', 'error_code' => '429'];
                    return 0;
                }
                if ($statusCode < 200 || $statusCode >= 300) {
                    $earlyOutcome = ['status' => 'uncertain_after_send', 'cause' => 'http_status'];
                    return 0;
                }
            }

            return $len;
        };

        $writeFn = static function ($handle, string $chunk) use (
            &$firstResponseByte,
            &$totalBytes,
            &$lineBuf,
            &$prevCr,
            &$abortCause,
            $processLine,
        ): int {
            $firstResponseByte = true;
            $len = strlen($chunk);
            $totalBytes += $len;
            if ($totalBytes > self::MAX_BYTES) {
                $abortCause = 'response_too_large';
                return 0;
            }

            $offset = 0;
            if ($prevCr && $len > 0 && $chunk[0] === "\n") {
                $offset = 1;
            }
            $prevCr = false;

            while ($offset < $len) {
                $span = strcspn($chunk, "\r\n", $offset);
                $lineBuf .= substr($chunk, $offset, $span);
                if (strlen($lineBuf) > self::MAX_LINE_BYTES) {
                    $abortCause = 'response_too_large';
                    return 0;
                }
                $offset += $span;
                if ($offset >= $len) {
                    break;
                }
                $delim = $chunk[$offset];
                ++$offset;
                if ($delim === "\r") {
                    if ($offset < $len) {
                        if ($chunk[$offset] === "\n") {
                            ++$offset;
                        }
                    } else {
                        $prevCr = true;
                    }
                }
                $line = $lineBuf;
                $lineBuf = '';
                if (!$processLine($line)) {
                    return 0;
                }
            }

            return $len;
        };

        $protocols = $this->allowHttp ? (CURLPROTO_HTTP | CURLPROTO_HTTPS) : CURLPROTO_HTTPS;
        curl_setopt_array($ch, [
            CURLOPT_POST => true,
            CURLOPT_POSTFIELDS => $payload,
            CURLOPT_HTTPHEADER => [
                'Accept: text/event-stream',
                'Content-Type: application/json',
                'Expect:',
            ],
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_MAXREDIRS => 0,
            CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_1_1,
            CURLOPT_PROTOCOLS => $protocols,
            CURLOPT_REDIR_PROTOCOLS => $protocols,
            CURLOPT_SSL_VERIFYPEER => true,
            CURLOPT_SSL_VERIFYHOST => 2,
            CURLOPT_PROXY => '',
            CURLOPT_NOSIGNAL => true,
            CURLOPT_FRESH_CONNECT => true,
            CURLOPT_FORBID_REUSE => true,
            CURLOPT_FAILONERROR => false,
            CURLOPT_RETURNTRANSFER => false,
            CURLOPT_CONNECTTIMEOUT_MS => $ttfbMs,
            CURLOPT_TIMEOUT_MS => $totalMs,
            CURLOPT_HEADERFUNCTION => $headerFn,
            CURLOPT_WRITEFUNCTION => $writeFn,
        ]);

        curl_multi_add_handle($mh, $ch);
        $startNs = hrtime(true);
        $ttfbDeadlineNs = $startNs + $ttfbMs * 1_000_000;
        $totalDeadlineNs = $startNs + $totalMs * 1_000_000;

        try {
            $active = 0;
            do {
                $mrc = curl_multi_exec($mh, $active);
            } while ($mrc === CURLM_CALL_MULTI_PERFORM);

            while ($active > 0 && $mrc === CURLM_OK) {
                if ($earlyOutcome !== null || $completedOutcome !== null || $abortCause !== null) {
                    break;
                }
                $nowNs = hrtime(true);
                if ($nowNs >= $totalDeadlineNs) {
                    $timedOutCause = 'total_timeout';
                    break;
                }
                if (!$firstResponseByte && $nowNs >= $ttfbDeadlineNs) {
                    $timedOutCause = 'ttfb_timeout';
                    break;
                }
                $waitUntilNs = $firstResponseByte ? $totalDeadlineNs : min($ttfbDeadlineNs, $totalDeadlineNs);
                $waitSec = max(0.001, min(0.02, ($waitUntilNs - $nowNs) / 1_000_000_000));
                if (curl_multi_select($mh, $waitSec) === -1) {
                    usleep(1000);
                }
                do {
                    $mrc = curl_multi_exec($mh, $active);
                } while ($mrc === CURLM_CALL_MULTI_PERFORM);
            }

            if ($completedOutcome !== null) {
                /** @var array{status: 'completed', parts: list<array<string, mixed>>, finish_reason: string, provider_ref: string, usage: array<string, int|string>|null} $completedOutcome */
                return $completedOutcome;
            }
            if ($earlyOutcome !== null) {
                /** @var array{status: 'refused_before_send'|'uncertain_after_send', error_code?: string, cause?: string} $earlyOutcome */
                return $earlyOutcome;
            }
            if ($abortCause !== null) {
                return ['status' => 'uncertain_after_send', 'cause' => $abortCause];
            }

            $multiInfo = curl_multi_info_read($mh);
            $errno = curl_errno($ch);
            if ($errno === 0 && is_array($multiInfo) && isset($multiInfo['result']) && is_int($multiInfo['result'])) {
                $errno = $multiInfo['result'];
            }
            $requestSize = (int) curl_getinfo($ch, CURLINFO_REQUEST_SIZE);
            if ($timedOutCause !== null) {
                return $requestSize === 0
                    ? ['status' => 'refused_before_send', 'error_code' => 'connection_refused']
                    : ['status' => 'uncertain_after_send', 'cause' => $timedOutCause];
            }

            if (in_array($errno, [CURLE_COULDNT_CONNECT, CURLE_COULDNT_RESOLVE_HOST, CURLE_COULDNT_RESOLVE_PROXY, CURLE_URL_MALFORMAT], true)) {
                return ['status' => 'refused_before_send', 'error_code' => 'connection_refused'];
            }
            if ($errno === CURLE_OPERATION_TIMEDOUT) {
                if ($requestSize === 0) {
                    return ['status' => 'refused_before_send', 'error_code' => 'connection_refused'];
                }
                $cause = ($firstResponseByte || $totalMs <= $ttfbMs || hrtime(true) >= $totalDeadlineNs)
                    ? 'total_timeout'
                    : 'ttfb_timeout';
                return ['status' => 'uncertain_after_send', 'cause' => $cause];
            }

            return ['status' => 'uncertain_after_send', 'cause' => 'stream_interrupted'];
        } finally {
            curl_multi_remove_handle($mh, $ch);
            curl_multi_close($mh);
        }
    }

    /**
     * @return array<string, mixed>
     */
    private static function normalizePart(mixed $part): array
    {
        if ($part instanceof stdClass || is_array($part)) {
            /** @var array<string, mixed> $converted */
            $converted = JsonObjectNormalizer::toArray($part);
            return $converted;
        }

        return ['type' => 'text', 'text' => is_scalar($part) ? (string) $part : ''];
    }

    /**
     * @return array<string, int|string>
     */
    private static function normalizeUsage(stdClass $usage): array
    {
        $out = [];
        foreach (get_object_vars($usage) as $k => $v) {
            if (is_int($v) || is_string($v)) {
                $out[(string) $k] = $v;
            } elseif (is_float($v)) {
                $out[(string) $k] = (string) $v;
            }
        }

        return $out;
    }
}

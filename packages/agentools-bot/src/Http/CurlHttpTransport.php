<?php

declare(strict_types=1);

namespace AgenTools\Bot\Http;

use RuntimeException;

/**
 * Hardened libcurl single-shot HTTP transport enforcing TLS verification,
 * disabled proxies/redirects, bounded response reads, and protocol pinning.
 */
final class CurlHttpTransport implements HttpTransportInterface
{
    public function __construct(
        private readonly bool $allowHttp = false,
    ) {
    }

    /**
     * @param 'GET'|'POST'|'PUT' $method
     * @param list<string> $headers
     * @return array{status: int, body: string}
     */
    public function send(
        string $method,
        string $url,
        array $headers,
        ?string $body,
        int $timeoutMs,
        int $maxBytes,
    ): array {
        $ch = curl_init($url);
        $buffer = '';
        $overflow = false;
        $protocols = $this->allowHttp ? (CURLPROTO_HTTP | CURLPROTO_HTTPS) : CURLPROTO_HTTPS;

        $options = [
            CURLOPT_CUSTOMREQUEST => $method,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_MAXREDIRS => 0,
            CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_1_1,
            CURLOPT_PROTOCOLS => $protocols,
            CURLOPT_REDIR_PROTOCOLS => $protocols,
            CURLOPT_SSL_VERIFYPEER => true,
            CURLOPT_SSL_VERIFYHOST => 2,
            CURLOPT_PROXY => '',
            CURLOPT_NOSIGNAL => true,
            CURLOPT_RETURNTRANSFER => false,
            CURLOPT_FAILONERROR => false,
            CURLOPT_TIMEOUT_MS => $timeoutMs,
            CURLOPT_CONNECTTIMEOUT_MS => min($timeoutMs, 5000),
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_WRITEFUNCTION => static function ($handle, string $chunk) use (&$buffer, &$overflow, $maxBytes): int {
                $len = strlen($chunk);
                if (strlen($buffer) + $len > $maxBytes) {
                    $overflow = true;
                    return 0;
                }
                $buffer .= $chunk;
                return $len;
            },
        ];

        if ($body !== null) {
            $options[CURLOPT_POSTFIELDS] = $body;
        }
        curl_setopt_array($ch, $options);

        curl_exec($ch);
        $errno = curl_errno($ch);
        $error = curl_error($ch);
        $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
        unset($ch);

        if ($overflow) {
            throw new RuntimeException('Loqum transport error: response exceeds size limit');
        }
        if ($errno !== 0) {
            throw new RuntimeException("Loqum transport error ({$errno}): {$error}");
        }

        return ['status' => $status, 'body' => $buffer];
    }
}

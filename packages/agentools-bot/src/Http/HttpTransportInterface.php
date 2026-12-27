<?php

declare(strict_types=1);

namespace AgenTools\Bot\Http;

/**
 * Injectable single-shot HTTP transport port (zero automatic retries, zero redirects).
 */
interface HttpTransportInterface
{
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
    ): array;
}

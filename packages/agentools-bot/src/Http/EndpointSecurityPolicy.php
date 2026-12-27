<?php

declare(strict_types=1);

namespace AgenTools\Bot\Http;

use InvalidArgumentException;

/**
 * Validates outbound HTTP endpoint URLs and header values against cleartext,
 * CRLF header injection, embedded credentials, and SSRF targets.
 */
final readonly class EndpointSecurityPolicy
{
    public function __construct(
        public bool $allowInsecureLoopback = false,
        public bool $allowPrivateNetworks = false,
    ) {
    }

    /**
     * Validate and normalize an origin (no query/fragment/userinfo).
     *
     * @return array{origin: string, basePath: string, scheme: string, host: string}
     */
    public function validateOrigin(string $url, string $label = 'endpoint'): array
    {
        $parts = $this->parseAndValidateCommon($url, $label, forbidQueryAndFragment: true);
        $port = isset($parts['port']) ? ':' . (string) $parts['port'] : '';

        return [
            'origin' => "{$parts['scheme']}://{$parts['host']}{$port}",
            'basePath' => rtrim((string) ($parts['path'] ?? ''), '/'),
            'scheme' => $parts['scheme'],
            'host' => $parts['host'],
        ];
    }

    public function validateEndpoint(string $url, string $label = 'endpoint'): string
    {
        $this->parseAndValidateCommon($url, $label, forbidQueryAndFragment: true);

        return $url;
    }

    public function assertSafeHeaderValue(#[\SensitiveParameter] string $value, string $label = 'header'): void
    {
        if ($value === '' || preg_match('/[\r\n\x00]/', $value) === 1) {
            throw new InvalidArgumentException("invalid {$label}");
        }
    }

    public function isLoopbackHost(string $host): bool
    {
        $trimmed = trim($host, '[]');
        $lower = strtolower($trimmed);
        if ($lower === 'localhost' || $lower === '::1') {
            return true;
        }
        if (filter_var($trimmed, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) !== false) {
            return str_starts_with($trimmed, '127.');
        }

        return false;
    }

    /**
     * @return array{scheme: string, host: string, port?: int, path?: string}
     */
    private function parseAndValidateCommon(string $url, string $label, bool $forbidQueryAndFragment): array
    {
        if ($url === '' || preg_match('/[\r\n\x00]/', $url) === 1) {
            throw new InvalidArgumentException("invalid {$label}");
        }
        $parts = parse_url($url);
        if (!is_array($parts)) {
            throw new InvalidArgumentException("invalid {$label}");
        }
        $scheme = strtolower((string) ($parts['scheme'] ?? ''));
        $host = (string) ($parts['host'] ?? '');
        if ($host === '' || isset($parts['user']) || isset($parts['pass'])) {
            throw new InvalidArgumentException("invalid {$label}");
        }
        if ($forbidQueryAndFragment && (isset($parts['query']) || isset($parts['fragment']))) {
            throw new InvalidArgumentException("invalid {$label}");
        }
        $isLoopback = $this->isLoopbackHost($host);
        if ($scheme === 'http') {
            if (!$this->allowInsecureLoopback || !$isLoopback) {
                throw new InvalidArgumentException("insecure {$label}");
            }
        } elseif ($scheme !== 'https') {
            throw new InvalidArgumentException("invalid {$label}");
        }

        $trimmed = trim($host, '[]');
        if (!$this->allowPrivateNetworks && !$isLoopback && filter_var($trimmed, FILTER_VALIDATE_IP) !== false) {
            $isPublic = filter_var(
                $trimmed,
                FILTER_VALIDATE_IP,
                FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE,
            ) !== false;
            if (!$isPublic) {
                throw new InvalidArgumentException("forbidden {$label}");
            }
        }

        /** @var array{scheme: string, host: string, port?: int, path?: string} $result */
        $result = [
            'scheme' => $scheme,
            'host' => $host,
        ];
        if (isset($parts['port'])) {
            $result['port'] = (int) $parts['port'];
        }
        if (isset($parts['path'])) {
            $result['path'] = (string) $parts['path'];
        }

        return $result;
    }
}

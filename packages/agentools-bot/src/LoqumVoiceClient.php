<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Bot\Http\CurlHttpTransport;
use AgenTools\Bot\Http\EndpointSecurityPolicy;
use AgenTools\Bot\Http\HttpTransportInterface;
use AgenTools\Bot\Voice\VoiceSchemaValidator;
use AgenTools\Ports\VoicePluginPort;
use InvalidArgumentException;
use JsonException;
use RuntimeException;

/**
 * Pure PHP HTTP client implementing the universal `voice/1` Loqum OCI plugin contract (D15-D17).
 * Zero school-specific fields, zero automatic HTTP retries, zero redirects.
 */
final class LoqumVoiceClient implements VoicePluginPort
{
    private const int MAX_RESPONSE_BYTES = 4 * 1024 * 1024;
    private const int MAX_ERROR_PREVIEW_BYTES = 256;

    private readonly string $baseOrigin;
    private readonly string $basePath;
    private readonly HttpTransportInterface $transport;
    private readonly VoiceSchemaValidator $validator;

    public function __construct(
        string $origin,
        #[\SensitiveParameter] private readonly string $jwt,
        private readonly int $timeoutMs = 30000,
        bool $allowInsecureLoopback = false,
        ?HttpTransportInterface $transport = null,
        ?VoiceSchemaValidator $validator = null,
        ?EndpointSecurityPolicy $policy = null,
        private readonly int $maxResponseBytes = self::MAX_RESPONSE_BYTES,
    ) {
        if ($this->timeoutMs < 1 || $this->maxResponseBytes < 1) {
            throw new InvalidArgumentException('invalid voice/1 origin or credentials');
        }
        $security = $policy ?? new EndpointSecurityPolicy(allowInsecureLoopback: $allowInsecureLoopback);
        $security->assertSafeHeaderValue($this->jwt, 'voice/1 credentials');
        $parsed = $security->validateOrigin($origin, 'voice/1 origin');

        $this->baseOrigin = $parsed['origin'];
        $this->basePath = $parsed['basePath'];
        $this->transport = $transport ?? new CurlHttpTransport(allowHttp: $parsed['scheme'] === 'http');
        $this->validator = $validator ?? new VoiceSchemaValidator();
    }

    /** @return array<string, mixed> */
    public function __debugInfo(): array
    {
        return [
            'baseOrigin' => $this->baseOrigin,
            'basePath' => $this->basePath,
            'jwt' => '[redacted]',
            'timeoutMs' => $this->timeoutMs,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function capabilities(): array
    {
        $result = $this->request('GET', ['capabilities']);
        $this->validator->validateDefinition('CapabilitiesResponse', $result);

        return $result;
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function openSession(array $request): array
    {
        $this->validator->assertNoProductFields($request);
        $host = $request['host'] ?? null;
        $sessionRef = is_array($host) ? ($host['session_ref'] ?? null) : null;
        $digest = $request['host_capabilities_digest'] ?? null;
        if (
            !is_string($sessionRef)
            || $sessionRef === ''
            || !is_string($digest)
            || preg_match('~^sha-256:[0-9a-f]{64}$~D', $digest) !== 1
        ) {
            throw new InvalidArgumentException('invalid voice/1 session');
        }

        return $this->request('POST', ['sessions'], body: $request);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function findSessionByRef(string $sessionRef): ?array
    {
        return $this->request('GET', ['sessions', 'by-ref', $sessionRef], allowNotFound: true);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function openUtterance(string $sessionId, string $inputKey, array $request): array
    {
        $this->validator->assertNoProductFields($request);
        $this->validator->validateDefinition('UtteranceOpenRequest', $request);

        return $this->request('PUT', ['sessions', $sessionId, 'voice', 'utterances', $inputKey], body: $request);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function finalizeUtterance(string $sessionId, string $inputKey, array $request): array
    {
        $this->validator->assertNoProductFields($request);
        $this->validator->validateDefinition('UtteranceFinalizeRequest', $request);

        $segments = $request['segments'] ?? null;
        if (!is_array($segments) || !array_is_list($segments)) {
            throw new InvalidArgumentException('invalid voice/1 segments');
        }

        $normalized = [];
        foreach ($segments as $index => $segment) {
            if (!is_array($segment) || ($segment['position'] ?? null) !== $index || !is_string($segment['text'] ?? null)) {
                throw new InvalidArgumentException('invalid voice/1 position');
            }
            $segment['text'] = PlayoutCalculator::normalizeNfc($segment['text']);
            $normalized[] = $segment;
        }
        $request['segments'] = $normalized;
        $this->validator->validateDefinition('UtteranceFinalizeRequest', $request);

        return $this->request(
            'POST',
            ['sessions', $sessionId, 'voice', 'utterances', $inputKey, 'finalize'],
            body: $request,
        );
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function speak(string $sessionId, array $request): array
    {
        $this->validator->assertNoProductFields($request);
        $this->validator->validateDefinition('SpeakRequest', $request);

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'speak'], body: $request);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function findSpeak(string $sessionId, string $speakKey): ?array
    {
        return $this->request('GET', ['sessions', $sessionId, 'voice', 'speak', $speakKey], allowNotFound: true);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function interrupt(string $sessionId, array $request): array
    {
        $this->validator->assertNoProductFields($request);
        if (
            !is_int($request['generation_epoch'] ?? null)
            || $request['generation_epoch'] < 1
            || !is_int($request['media_epoch'] ?? null)
            || $request['media_epoch'] < 1
            || !is_string($request['reason'] ?? null)
            || $request['reason'] === ''
        ) {
            throw new InvalidArgumentException('invalid voice/1 interrupt');
        }

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'interrupt'], body: $request);
    }

    /**
     * @param array<string, mixed> $request
     * @return array<string, mixed>
     */
    public function acknowledgeInteractiveCommand(string $sessionId, array $request): array
    {
        $this->validator->assertNoProductFields($request);
        $this->validator->validateDefinition('InteractiveAckRequest', $request);

        return $this->request('POST', ['sessions', $sessionId, 'voice', 'interactive', 'ack'], body: $request);
    }

    /**
     * @return array<string, mixed>
     */
    public function pullEvents(string $sessionId, int $afterSeq): array
    {
        if ($afterSeq < 0) {
            throw new InvalidArgumentException('invalid voice/1 after_seq');
        }
        $batch = $this->request('GET', ['sessions', $sessionId, 'events'], ['after_seq' => (string) $afterSeq]);

        /** @var array<string, mixed> $normalized */
        $normalized = $this->validator->normalizeClosures($batch);

        return $normalized;
    }

    /**
     * @return array<string, mixed>
     */
    public function closeSession(string $sessionId, string $reason): array
    {
        if ($reason === '') {
            throw new InvalidArgumentException('invalid voice/1 close reason');
        }

        return $this->request('POST', ['sessions', $sessionId, 'close'], body: ['reason' => $reason]);
    }

    /**
     * @return array<string, mixed>|null
     */
    public function readUsageReceipt(string $sessionId, string $attemptRef): ?array
    {
        if ($attemptRef === '') {
            throw new InvalidArgumentException('invalid voice/1 attempt_ref');
        }
        $receipt = $this->request(
            'GET',
            ['sessions', $sessionId, 'usage'],
            ['attempt' => $attemptRef],
            allowNotFound: true,
        );
        if ($receipt !== null) {
            $this->validator->validateDefinition('UsageReceipt', $receipt);
        }

        return $receipt;
    }

    /**
     * @param 'GET'|'POST'|'PUT' $method
     * @param list<string> $segments
     * @param array<string, string> $query
     * @param array<string, mixed>|null $body
     * @return ($allowNotFound is true ? array<string, mixed>|null : array<string, mixed>)
     */
    private function request(
        string $method,
        array $segments,
        array $query = [],
        ?array $body = null,
        bool $allowNotFound = false,
    ): ?array {
        $encodedSegments = [];
        foreach ($segments as $segment) {
            if (
                $segment === ''
                || $segment === '.'
                || $segment === '..'
                || preg_match('/[\x00-\x1f\x7f]/', $segment) === 1
                || mb_strlen($segment, 'UTF-8') > 256
            ) {
                throw new InvalidArgumentException('invalid voice/1 identifier');
            }
            $encodedSegments[] = rawurlencode($segment);
        }

        $url = $this->baseOrigin . $this->basePath . '/v1/' . implode('/', $encodedSegments);
        if ($query !== []) {
            $url .= '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986);
        }

        $headers = [
            'Authorization: Bearer ' . $this->jwt,
            'Accept: application/json',
            'Expect:',
        ];
        $jsonBody = null;
        if ($body !== null) {
            $jsonBody = json_encode($body, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
            $headers[] = 'Content-Type: application/json';
        }

        $response = $this->transport->send($method, $url, $headers, $jsonBody, $this->timeoutMs, $this->maxResponseBytes);
        $status = $response['status'];
        $raw = $response['body'];

        if ($allowNotFound && $status === 404) {
            return null;
        }

        if ($status < 200 || $status >= 300) {
            $preview = preg_replace('/[\x00-\x1f\x7f]+/', ' ', substr($raw, 0, self::MAX_ERROR_PREVIEW_BYTES)) ?? '';
            throw new RuntimeException("Loqum gateway error {$status}: {$preview}", $status);
        }

        if ($status === 204 || $raw === '') {
            return [];
        }

        try {
            $decoded = json_decode($raw, true, 512, JSON_THROW_ON_ERROR);
        } catch (JsonException $e) {
            throw new RuntimeException('invalid voice/1 response json', previous: $e);
        }

        if (!is_array($decoded)) {
            throw new RuntimeException('invalid voice/1 response payload');
        }

        /** @var array<string, mixed> $decoded */
        return $decoded;
    }
}

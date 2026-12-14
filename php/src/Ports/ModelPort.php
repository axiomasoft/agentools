<?php

declare(strict_types=1);

namespace AgenTools\Ports;

interface ModelPort
{
    /**
     * Execute EXACTLY ONE physical model request for `$request['attempt_id']`.
     * ZERO hidden HTTP/SDK retries or silent truncation allowed!
     *
     * @param  array<string, mixed>  $request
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
    public function invokeOnce(array $request): array;
}

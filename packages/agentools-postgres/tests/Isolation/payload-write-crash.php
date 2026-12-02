<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Postgres\Payloads;

use AgenToolsPlatform\Core\Security\ExecutionContext;

// Process fault after the actual backend flush, before atomic rename. This
// function exists only in this child; the parent uses the native fsync.
function fsync(mixed $stream): bool
{
    if (!is_resource($stream) || !\fsync($stream)) {
        return false;
    }
    exit(73);
}

require dirname(__DIR__, 2).'/vendor/autoload.php';

$raw = stream_get_contents(STDIN);
if (!is_string($raw)) { throw new \RuntimeException('Missing crash payload'); }
$payload = unserialize($raw);
if (!is_array($payload)) { throw new \RuntimeException('Invalid crash payload'); }
$directory = $payload[0] ?? null;
$context = $payload[1] ?? null;
$handle = $payload[2] ?? null;
$operation = $payload[3] ?? null;
if (!is_string($directory) || !$context instanceof ExecutionContext || !$handle instanceof PayloadHandle || !is_string($operation)) {
    throw new \RuntimeException('Invalid crash payload');
}
$store = new FileEncryptedPayloadStore($directory, static fn (): string => str_repeat('k', SODIUM_CRYPTO_SECRETBOX_KEYBYTES));
if ($operation === 'put') {
    $store->put($context, $handle, 'CRASH-LEFT-CIPHERTEXT');
} else {
    $store->purge($context, $handle, 'crashed-purge');
}
exit(74);

<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Postgres\Payloads;

use AgenToolsPlatform\Core\Common\{ContractViolation, ErrorCode, IntegrityConflict, Ref};
use AgenToolsPlatform\Core\Security\ExecutionContext;
use AgenToolsPlatform\Postgres\Runtime\StorageFailure;

/** Explicit private disk backend. Keys are resolved per operation; policy remains in PayloadRepository. */
final readonly class FileEncryptedPayloadStore implements EncryptedPayloadStore
{
    private const int MAX_ENCRYPTED_BYTES = 64 * 1024 * 1024;
    private string $root;

    /** @param \Closure(Ref):string $keyProvider Returns an exact sodium key; never a model-supplied key. */
    public function __construct(string $root, private \Closure $keyProvider)
    {
        $resolved=realpath($root);
        $permissions=$resolved===false?false:fileperms($resolved);
        if ($resolved===false || !is_dir($resolved) || is_link($root) || $resolved===DIRECTORY_SEPARATOR
            || $permissions===false || ($permissions & 0077)!==0
            || !function_exists('sodium_crypto_aead_xchacha20poly1305_ietf_encrypt')
            || !function_exists('sodium_crypto_secretbox_open')) {
            throw new \InvalidArgumentException('Existing private payload directory and sodium required');
        }
        $this->root=$resolved;
    }

    public function put(ExecutionContext $context, PayloadHandle $handle, string $bytes): void
    {
        $this->locked($context,$handle,function (string $path, string $id) use ($handle,$bytes): void {
            if (is_file($path.'.purged')) {
                throw new IntegrityConflict('Payload tombstone cannot be reopened');
            }
            if (is_file($path)) {
                if (!hash_equals(hash('sha256',$this->decode($handle,$path,$id)),hash('sha256',$bytes))) {
                    throw new IntegrityConflict('Encrypted payload identity conflict');
                }
                return;
            }
            $key=$this->key($handle);
            try {
                $nonce=random_bytes(SODIUM_CRYPTO_AEAD_XCHACHA20POLY1305_IETF_NPUBBYTES);
                $aad='ATPS2|'.$id;
                $cipher=sodium_crypto_aead_xchacha20poly1305_ietf_encrypt($bytes,$aad,$nonce,$key);
                $this->write($path,'ATPS2'.$nonce.$cipher);
            } finally {
                sodium_memzero($key);
            }
        });
    }

    public function read(ExecutionContext $context, PayloadHandle $handle): string
    {
        return $this->locked($context,$handle,function (string $path, string $id) use ($handle): string {
            if (is_file($path.'.purged')) {
                throw new ContractViolation(ErrorCode::AccessDenied);
            }
            return $this->decode($handle,$path,$id);
        });
    }

    public function supportsIdempotentPurge(): bool
    {
        return true;
    }

    public function purge(ExecutionContext $context, PayloadHandle $handle, string $operationKey): void
    {
        if ($operationKey==='') {
            throw new ContractViolation(ErrorCode::InvalidInput);
        }
        $this->locked($context,$handle,function (string $path, string $_id) use ($operationKey): void {
            // Tombstone first: crash/restart must never permit a put to recreate erased work.
            if (!is_file($path.'.purged')) {
                $this->write($path.'.purged',hash('sha256',$operationKey));
            }
            if (is_file($path) && !unlink($path)) {
                throw new StorageFailure();
            }
            // Writes killed before rename still belong to this exact handle. SQL
            // reserves purge before entering this backend; the handle lock excludes
            // a concurrent writer. Do not infer ownership of legacy write-* files.
            $this->purgeStagedWrites($path);
            $this->syncDirectory();
        });
    }

    public function reset(): void
    {
        // No decrypted payload, resolved key, handle or credentials are cached by this backend.
    }

    private function key(PayloadHandle $handle): string
    {
        try {
            $key=($this->keyProvider)($handle->encryptionKeyRef);
        } catch (\Throwable) {
            throw new StorageFailure();
        }
        if (strlen($key)!==SODIUM_CRYPTO_SECRETBOX_KEYBYTES) {
            sodium_memzero($key);
            throw new StorageFailure();
        }
        return $key;
    }

    private function decode(PayloadHandle $handle, string $path, string $id): string
    {
        if (!is_file($path)) {
            throw new StorageFailure();
        }
        $size=filesize($path);
        if ($size===false || $size>self::MAX_ENCRYPTED_BYTES) {
            throw new StorageFailure();
        }
        $blob=file_get_contents($path,false,null,0,self::MAX_ENCRYPTED_BYTES+1);
        if (!is_string($blob) || strlen($blob)>self::MAX_ENCRYPTED_BYTES) {
            throw new StorageFailure();
        }
        if (str_starts_with($blob,'ATPS2')) {
            if (strlen($blob)<5+SODIUM_CRYPTO_AEAD_XCHACHA20POLY1305_IETF_NPUBBYTES+SODIUM_CRYPTO_AEAD_XCHACHA20POLY1305_IETF_ABYTES) {
                throw new StorageFailure();
            }
            $key=$this->key($handle);
            try {
                $nonce=substr($blob,5,SODIUM_CRYPTO_AEAD_XCHACHA20POLY1305_IETF_NPUBBYTES);
                $ciphertext=substr($blob,5+SODIUM_CRYPTO_AEAD_XCHACHA20POLY1305_IETF_NPUBBYTES);
                $bytes=sodium_crypto_aead_xchacha20poly1305_ietf_decrypt($ciphertext,'ATPS2|'.$id,$nonce,$key);
                if ($bytes===false) {
                    throw new IntegrityConflict('Encrypted payload authentication failed');
                }
                return $bytes;
            } finally {
                sodium_memzero($key);
            }
        }
        if (!str_starts_with($blob,'ATPS1') || strlen($blob)<5+SODIUM_CRYPTO_SECRETBOX_NONCEBYTES+SODIUM_CRYPTO_SECRETBOX_MACBYTES) {
            throw new StorageFailure();
        }
        $key=$this->key($handle);
        try {
            $bytes=sodium_crypto_secretbox_open(substr($blob,5+SODIUM_CRYPTO_SECRETBOX_NONCEBYTES),
                substr($blob,5,SODIUM_CRYPTO_SECRETBOX_NONCEBYTES),$key);
            if ($bytes===false) {
                throw new IntegrityConflict('Encrypted payload authentication failed');
            }
            return $bytes;
        } finally {
            sodium_memzero($key);
        }
    }

    /**
     * @template T
     * @param \Closure(string,string):T $operation
     * @return T
     */
    private function locked(ExecutionContext $context, PayloadHandle $handle, \Closure $operation): mixed
    {
        $context->identity->tenant->assertSame($handle->slot->tenant);
        $id=hash('sha256',json_encode([$handle->slot->toArray(),$handle->encryptedRef->toArray(),$handle->encryptionKeyRef->toArray()],JSON_THROW_ON_ERROR));
        $path=$this->root.DIRECTORY_SEPARATOR.$id;
        if (is_link($path) || is_link($path.'.lock') || is_link($path.'.purged')) {
            throw new StorageFailure();
        }
        $lock=fopen($path.'.lock','c+b');
        if ($lock===false) {
            throw new StorageFailure();
        }
        @chmod($path.'.lock',0600);
        try {
            if (!flock($lock,LOCK_EX)) {
                throw new StorageFailure();
            }
            return $operation($path,$id);
        } finally {
            flock($lock,LOCK_UN);
            fclose($lock);
        }
    }

    private function write(string $path, string $bytes): void
    {
        // Keep the target's identity even if the process dies before rename.
        // A global write-* name cannot be associated with its SQL payload/hold.
        $temporary=$path.'.write-'.bin2hex(random_bytes(16));
        $file=null;
        try {
            $file=fopen($temporary,'x+b');
            if ($file===false || !chmod($temporary,0600)) {
                throw new StorageFailure();
            }
            if (fwrite($file,$bytes)!==strlen($bytes) || !fflush($file) || !fsync($file)) {
                throw new StorageFailure();
            }
            fclose($file);
            $file=null;
            if (!rename($temporary,$path)) {
                throw new StorageFailure();
            }
            // fsync(file) alone does not make the new directory entry durable.
            // In particular the purge tombstone must survive before unlinking ciphertext.
            $this->syncDirectory();
        } finally {
            if (is_resource($file)) {
                fclose($file);
            }
            if (is_file($temporary)) {
                unlink($temporary);
            }
        }
    }

    private function purgeStagedWrites(string $path): void
    {
        foreach ([$path.'.write-*', $path.'.purged.write-*'] as $pattern) {
            $files=glob($pattern);
            if ($files===false) {
                throw new StorageFailure();
            }
            foreach ($files as $file) {
                if (preg_match('/\.write-[a-f0-9]{32}\z/', $file)!==1
                    || is_link($file) || !is_file($file) || !unlink($file)) {
                    throw new StorageFailure();
                }
            }
        }
    }

    private function syncDirectory(): void
    {
        $directory=fopen($this->root,'r');
        if ($directory===false) {
            throw new StorageFailure();
        }
        try {
            if (!fsync($directory)) {
                throw new StorageFailure();
            }
        } finally {
            fclose($directory);
        }
    }
}

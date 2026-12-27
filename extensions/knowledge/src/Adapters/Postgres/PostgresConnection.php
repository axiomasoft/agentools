<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Knowledge\Adapters\Postgres;

use PDO;
use PDOException;

/**
 * Shared hardened PostgreSQL boundary helper for the knowledge extension.
 * Rejects system/public schemas, disables emulated prepares, enforces READ COMMITTED,
 * and avoids leaking raw SQL diagnostics across transaction boundaries.
 */
final class PostgresConnection
{
    public static function validate(PDO $pdo, string $schema): void
    {
        if (
            $pdo->getAttribute(PDO::ATTR_DRIVER_NAME) !== 'pgsql'
            || preg_match('/\A[a-z][a-z0-9_]{0,62}\z/D', $schema) !== 1
            || in_array($schema, ['public', 'information_schema'], true)
            || str_starts_with($schema, 'pg_')
        ) {
            throw new \InvalidArgumentException('PostgreSQL and explicit application schema required');
        }
        $pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $pdo->setAttribute(PDO::ATTR_EMULATE_PREPARES, false);
    }

    /**
     * @template T
     * @param \Closure(): T $operation
     * @return T
     */
    public static function transaction(PDO $pdo, string $schema, \Closure $operation): mixed
    {
        if ($pdo->inTransaction()) {
            throw new \LogicException('Knowledge requires its own transaction boundary');
        }
        $pdo->beginTransaction();
        try {
            $pdo->exec('SET TRANSACTION ISOLATION LEVEL READ COMMITTED');
            $pdo->exec('SET LOCAL search_path TO "' . $schema . '", pg_catalog');
            $result = $operation();
            $pdo->commit();
            return $result;
        } catch (PDOException) {
            self::rollbackIfActive($pdo);
            throw new \RuntimeException('Knowledge database operation failed');
        } catch (\Throwable $error) {
            self::rollbackIfActive($pdo);
            throw $error;
        }
    }

    private static function rollbackIfActive(PDO $pdo): void
    {
        if ($pdo->inTransaction()) {
            $pdo->rollBack();
        }
    }

    public static function lockSchemaInstall(PDO $pdo, string $schema): void
    {
        $stmt = $pdo->prepare('SELECT pg_advisory_xact_lock(hashtextextended(current_database() || ?, 0))');
        $stmt->execute(['.knowledge.' . $schema]);
    }
}

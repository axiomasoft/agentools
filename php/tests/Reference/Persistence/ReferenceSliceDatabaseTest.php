<?php

declare(strict_types=1);

namespace AgenTools\Tests\Reference\Persistence;

use AgenTools\Reference\Persistence\ReferenceSliceDatabase;
use PHPUnit\Framework\TestCase;

final class ReferenceSliceDatabaseTest extends TestCase
{
    /** One SQLite schema install. An identical reapply does not run the script again. */
    public function testSchemaInstallIsIdempotent(): void
    {
        $database = ReferenceSliceDatabase::open(':memory:');
        self::assertSame(1, $database->currentVersion());

        $database->migrateUp();
        self::assertSame(1, $database->currentVersion());
    }
}

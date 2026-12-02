<?php

declare(strict_types=1);

namespace AgenTools\Tests\Schema;

use AgenTools\Schema\CanonicalizationException;
use AgenTools\Schema\Canonicalizer;
use PHPUnit\Framework\TestCase;

final class CanonicalizationCodeGapTest extends TestCase
{
    /** AOB-37; duplicate object names fail with the stable code recorded beside the golden input. */
    public function testDuplicateObjectNamesExposeTheFixtureCode(): void
    {
        $errors = glob(dirname(__DIR__, 3) . '/fixtures/*/golden/jcs/duplicate-keys.error.json') ?: [];
        self::assertNotEmpty($errors);
        $expected = json_decode((string) file_get_contents($errors[0]), true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($expected);
        $input = dirname($errors[0]) . '/duplicate-keys.input.json';

        try {
            (new Canonicalizer())->canonicalizeJson((string) file_get_contents($input));
            self::fail('Duplicate object names were canonicalized.');
        } catch (CanonicalizationException $exception) {
            self::assertSame($expected['code'], $exception->error->code);
        }
    }
}

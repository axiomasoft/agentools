<?php

declare(strict_types=1);

namespace AgenTools\Tests;

use AgenTools\Action\Actor;
use PHPUnit\Framework\TestCase;

final class PackageSmokeTest extends TestCase
{
    public function testComposerAutoloadExposesSdkClasses(): void
    {
        self::assertTrue(class_exists(Actor::class));
    }

    #[\PHPUnit\Framework\Attributes\DataProvider('autoloadRoots')]
    public function testEachFileDeclaresItsPsr4Type(string $directory, string $prefix): void
    {
        $root = dirname(__DIR__) . '/' . $directory;
        $files = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($root, \FilesystemIterator::SKIP_DOTS));
        $checked = 0;
        foreach ($files as $file) {
            if (!$file instanceof \SplFileInfo || $file->getExtension() !== 'php') {
                continue;
            }
            $relative = substr($file->getPathname(), strlen($root) + 1, -4);
            if ($directory === 'reference' && in_array($relative, ['conformance/adapter', 'conformance/product_slice_adapter'], true)) {
                continue;
            }
            $expected = $prefix . str_replace('/', '\\', $relative);
            self::assertSame([$expected], self::declaredTypes((string) file_get_contents($file->getPathname())), $relative . '.php');
            $checked++;
        }
        self::assertGreaterThan(0, $checked);
    }

    /** @return list<array{string, string}> */
    public static function autoloadRoots(): array
    {
        return [['src', 'AgenTools\\'], ['reference', 'AgenTools\\Reference\\']];
    }

    /** @return list<string> */
    private static function declaredTypes(string $source): array
    {
        $tokens = array_values(\PhpToken::tokenize($source));
        $namespace = '';
        $declared = [];
        foreach ($tokens as $index => $token) {
            if ($token->is(T_NAMESPACE)) {
                $name = self::nextSignificant($tokens, $index);
                $namespace = $name === null ? '' : $name->text;
                continue;
            }
            if (!$token->is([T_CLASS, T_INTERFACE, T_TRAIT, T_ENUM])) {
                continue;
            }
            $previous = $tokens[$index - 1] ?? null;
            if ($token->is(T_CLASS) && $previous !== null && $previous->is(T_DOUBLE_COLON)) {
                continue;
            }
            $name = self::nextSignificant($tokens, $index);
            if ($name === null || !$name->is(T_STRING)) {
                continue;
            }
            $declared[] = $namespace . '\\' . $name->text;
        }
        return $declared;
    }

    /** @param list<\PhpToken> $tokens */
    private static function nextSignificant(array $tokens, int $index): ?\PhpToken
    {
        for ($i = $index + 1, $n = count($tokens); $i < $n; $i++) {
            if (!$tokens[$i]->isIgnorable()) {
                return $tokens[$i];
            }
        }
        return null;
    }
}

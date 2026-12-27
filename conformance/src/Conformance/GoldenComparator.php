<?php

declare(strict_types=1);

namespace AgenTools\Conformance;

/** Два независимых сигнала: семантика JSON, затем байты сериализации. */
final class GoldenComparator
{
    /** @return list<string> */
    public static function compare(string $canonical, string $golden, string $canonicalGolden): array
    {
        if (str_starts_with($golden, 'sha-256:')) {
            return $canonical === $golden && $canonicalGolden === $golden ? [] : ['структурное расхождение: idempotency golden не совпал'];
        }
        try {
            $left = json_decode($canonical, false, 514, JSON_THROW_ON_ERROR);
            $right = json_decode($golden, false, 514, JSON_THROW_ON_ERROR);
        } catch (\JsonException $error) {
            return ['структурное расхождение: невалидный JSON ' . $error->getMessage()];
        }
        if (!self::jsonEquals($left, $right)) {
            return ['структурное расхождение: канонический JSON не равен golden'];
        }
        $signals = [];
        if ($canonical !== $golden) {
            $signals[] = 'дрейф сериализации: структура равна, байты отличаются';
        }
        if ($canonicalGolden !== $golden) {
            $signals[] = 'дрейф сериализации: повторная канонизация golden изменила байты';
        }
        return $signals;
    }

    private static function jsonEquals(mixed $left, mixed $right): bool
    {
        if ($left instanceof \stdClass && $right instanceof \stdClass) {
            $leftVars = get_object_vars($left);
            $rightVars = get_object_vars($right);
            if (count($leftVars) !== count($rightVars)) {
                return false;
            }
            foreach ($leftVars as $key => $value) {
                if (!array_key_exists($key, $rightVars) || !self::jsonEquals($value, $rightVars[$key])) {
                    return false;
                }
            }
            return true;
        }
        if (is_array($left) && is_array($right)) {
            if (count($left) !== count($right)) {
                return false;
            }
            foreach ($left as $index => $value) {
                if (!array_key_exists($index, $right) || !self::jsonEquals($value, $right[$index])) {
                    return false;
                }
            }
            return true;
        }
        if ((is_int($left) || is_float($left)) && (is_int($right) || is_float($right))) {
            return (float) $left === (float) $right;
        }
        return $left === $right;
    }
}

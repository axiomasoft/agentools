<?php

declare(strict_types=1);

namespace AgenTools\Bot;

use AgenTools\Schema\Canonicalizer;
use InvalidArgumentException;
use Normalizer;
use RuntimeException;

/**
 * Response-relative millisecond interval playout calculator and utterance segment digest helper (S04 §1.2, D17).
 */
final class PlayoutCalculator
{
    /**
     * Merge half-open response-relative intervals `[start, end)` clipped at `interruptedAtMs`
     * (and `totalDurationMs` when known) and attribute only verified word timings.
     *
     * @param list<array{start: int, end: int}> $rawPortions
     * @param list<array{word: string, start: int, end: int}>|null $words
     * @return array{
     *   union_played_ms: int,
     *   contiguous_prefix_ms: int,
     *   unknown_gap_ms: int,
     *   unplayed_tail_ms: ?int,
     *   heard_transcript: ?string,
     *   heard_certainty: 'confirmed_prefix'|'unknown',
     *   possibly_heard: list<array{word: string, start: int, end: int, certainty: 'partial'}>
     * }
     */
    public static function calculate(
        array $rawPortions,
        int $interruptedAtMs,
        ?int $totalDurationMs = null,
        ?array $words = null,
    ): array {
        if ($interruptedAtMs < 0 || ($totalDurationMs !== null && $totalDurationMs < 0)) {
            throw new InvalidArgumentException('Duration and interruption timestamps must be non-negative');
        }

        $end = $totalDurationMs !== null ? min($interruptedAtMs, $totalDurationMs) : $interruptedAtMs;

        $sorted = [];
        foreach ($rawPortions as $portion) {
            $sorted[] = [
                'start' => max(0, (int) $portion['start']),
                'end' => min((int) $portion['end'], $end),
            ];
        }
        usort($sorted, static fn (array $a, array $b): int => $a['start'] <=> $b['start'] ?: $a['end'] <=> $b['end']);

        /** @var list<array{start: int, end: int}> $merged */
        $merged = [];
        foreach ($sorted as $portion) {
            if ($portion['start'] >= $portion['end']) {
                continue;
            }
            $lastIdx = count($merged) - 1;
            if ($lastIdx >= 0 && $portion['start'] <= $merged[$lastIdx]['end']) {
                $merged[$lastIdx]['end'] = max($merged[$lastIdx]['end'], $portion['end']);
            } else {
                $merged[] = $portion;
            }
        }

        $unionPlayedMs = 0;
        foreach ($merged as $interval) {
            $unionPlayedMs += $interval['end'] - $interval['start'];
        }

        $contiguousPrefixMs = ($merged !== [] && $merged[0]['start'] === 0) ? $merged[0]['end'] : 0;
        $unknownGapMs = $end - $unionPlayedMs;
        $unplayedTailMs = $totalDurationMs !== null ? $totalDurationMs - $end : null;

        /** @var list<array{word: string, start: int, end: int, certainty: 'partial'}> $possiblyHeard */
        $possiblyHeard = [];
        $heardTranscript = null;
        $heardCertainty = 'unknown';

        if ($words !== null) {
            $confirmedWords = [];
            foreach ($words as $entry) {
                $wStart = (int) $entry['start'];
                $wEnd = (int) $entry['end'];
                if ($wStart < 0 || $wStart >= $wEnd) {
                    continue;
                }
                if ($wEnd <= $contiguousPrefixMs) {
                    $confirmedWords[] = (string) $entry['word'];
                    continue;
                }
                foreach ($merged as $interval) {
                    if ($interval['start'] <= $wStart && $wEnd <= $interval['end']) {
                        $possiblyHeard[] = [
                            'word' => (string) $entry['word'],
                            'start' => $wStart,
                            'end' => $wEnd,
                            'certainty' => 'partial',
                        ];
                        break;
                    }
                }
            }
            $heardTranscript = implode(' ', $confirmedWords);
            $heardCertainty = 'confirmed_prefix';
        }

        return [
            'union_played_ms' => $unionPlayedMs,
            'contiguous_prefix_ms' => $contiguousPrefixMs,
            'unknown_gap_ms' => $unknownGapMs,
            'unplayed_tail_ms' => $unplayedTailMs,
            'heard_transcript' => $heardTranscript,
            'heard_certainty' => $heardCertainty,
            'possibly_heard' => $possiblyHeard,
        ];
    }

    /**
     * Normalize utterance text to Unicode NFC, failing closed for non-ASCII input if Normalizer is unavailable.
     */
    public static function normalizeNfc(string $text): string
    {
        if (!mb_check_encoding($text, 'UTF-8')) {
            throw new InvalidArgumentException('Invalid UTF-8 in utterance segment');
        }
        if (class_exists(Normalizer::class)) {
            $nfc = Normalizer::normalize($text, Normalizer::FORM_C);
            if (!is_string($nfc)) {
                throw new InvalidArgumentException('Invalid UTF-8 in utterance segment');
            }
            return $nfc;
        }
        if (preg_match('/[^\x00-\x7F]/', $text) === 1) {
            throw new RuntimeException('Unicode NFC normalization requires ext-intl or symfony/polyfill-intl-normalizer');
        }

        return $text;
    }

    /**
     * Compute joined NFC text, UTF-8/codepoint lengths, and RFC 8785 segments_digest for finalized utterance segments.
     *
     * @param list<array{segment_id: string, position: int, text: string, start_ms?: int, end_ms?: int}> $segments
     * @return array{
     *   text: string,
     *   utf8_bytes: int,
     *   code_points: int,
     *   segments_canon: string,
     *   segments_digest: string,
     *   hash_profile: 'rfc8785-v1'
     * }
     */
    public static function finalizeSegments(array $segments): array
    {
        $texts = [];
        $triples = [];
        foreach ($segments as $index => $segment) {
            if ($segment['position'] !== $index) {
                throw new InvalidArgumentException('Utterance segment positions must be dense 0..n-1');
            }
            $text = self::normalizeNfc($segment['text']);
            $texts[] = $text;
            $triples[] = [$segment['segment_id'], $segment['position'], $text];
        }

        $joined = implode(' ', $texts);
        $canon = (new Canonicalizer())->canonicalize($triples);

        return [
            'text' => $joined,
            'utf8_bytes' => strlen($joined),
            'code_points' => mb_strlen($joined, 'UTF-8'),
            'segments_canon' => $canon,
            'segments_digest' => 'sha-256:' . hash('sha256', $canon),
            'hash_profile' => 'rfc8785-v1',
        ];
    }
}

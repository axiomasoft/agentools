//! Response-relative millisecond intervals and verified word attribution.
use agentools_core::{hash::digest, jcs::canonicalize};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use unicode_normalization::UnicodeNormalization;

/// Half-open played interval `[start, end)` in milliseconds.
#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
pub struct Portion {
    /// Inclusive start timestamp in milliseconds.
    pub start: u64,
    /// Exclusive end timestamp in milliseconds.
    pub end: u64,
}

/// Verified word timing entry aligned to audio playout.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Word {
    /// Spoken word token.
    pub word: String,
    /// Half-open word span in milliseconds.
    #[serde(flatten)]
    pub timing: Portion,
}

/// Word played inside a non-contiguous interval after an unknown gap.
#[derive(Debug, Serialize)]
pub struct PossibleWord {
    /// Word entry and timing.
    #[serde(flatten)]
    pub word: Word,
    /// Attribution certainty (`partial`).
    pub certainty: &'static str,
}

/// Aggregated playout accounting summary.
#[derive(Debug, Serialize)]
pub struct Playout {
    /// Total duration of merged played intervals.
    pub union_played_ms: u64,
    /// Contiguous played duration starting from `0`.
    pub contiguous_prefix_ms: u64,
    /// Unaccounted gap duration before `interrupted_at_ms`.
    pub unknown_gap_ms: u64,
    /// Remaining duration after `interrupted_at_ms`, when total duration is known.
    pub unplayed_tail_ms: Option<u64>,
    /// Confirmed contiguous prefix transcript when a word map is supplied.
    pub heard_transcript: Option<String>,
    /// Transcript certainty classification.
    pub heard_certainty: &'static str,
    /// Words overlapping non-contiguous played portions.
    pub possibly_heard: Vec<PossibleWord>,
}

/// Finalized utterance segment triple digest summary.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FinalizedSegments {
    /// Joined NFC text separated by single spaces.
    pub joined_text: String,
    /// Canonical RFC 8785 representation of `[segment_id, position, text]` triples.
    pub segments_canon: String,
    /// Tagged SHA-256 digest over `segments_canon`.
    pub segments_digest: String,
}

/// Normalize segment texts to NFC, join with spaces, and compute canonical digest.
pub fn finalize_segments(
    segments: &[(String, u64, String)],
) -> Result<FinalizedSegments, agentools_core::jcs::Error> {
    let mut ordered: Vec<(u64, &str, String)> = segments
        .iter()
        .map(|(id, pos, text)| (*pos, id.as_str(), text.nfc().collect()))
        .collect();
    ordered.sort_unstable_by_key(|(pos, _, _)| *pos);
    let joined_text = ordered
        .iter()
        .map(|(_, _, text)| text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let triples: Vec<Value> = ordered
        .iter()
        .map(|(pos, id, text)| json!([id, pos, text]))
        .collect();
    let segments_canon = canonicalize(&Value::Array(triples))?;
    let segments_digest = digest(&segments_canon);
    Ok(FinalizedSegments {
        joined_text,
        segments_canon,
        segments_digest,
    })
}

/// Merge half-open portions, clipping at interruption, with `O((W + M) log M)`
/// word attribution via two-pointer scan.
pub fn project(
    raw: &[Portion],
    interrupted_at_ms: u64,
    total_duration_ms: Option<u64>,
    words: Option<&[Word]>,
) -> Playout {
    let end = interrupted_at_ms.min(total_duration_ms.unwrap_or(u64::MAX));
    let mut portions = raw.to_vec();
    portions.sort_unstable_by_key(|p| p.start);
    let mut merged: Vec<Portion> = Vec::new();
    for mut p in portions {
        p.end = p.end.min(end);
        if p.start >= p.end {
            continue;
        }
        if let Some(last) = merged.last_mut()
            && p.start <= last.end
        {
            last.end = last.end.max(p.end);
        } else {
            merged.push(p);
        }
    }
    let union = merged.iter().map(|p| p.end - p.start).sum::<u64>();
    let prefix = merged.first().filter(|p| p.start == 0).map_or(0, |p| p.end);
    let mut possible_indexed: Vec<(usize, PossibleWord)> = Vec::new();
    let transcript = words.map(|words| {
        let mut sorted_words: Vec<(usize, &Word)> = words.iter().enumerate().collect();
        sorted_words.sort_unstable_by_key(|(_, w)| w.timing.start);
        let mut confirmed_indexed: Vec<(usize, &str)> = Vec::new();
        let mut m_idx = 0usize;
        for (orig_idx, word) in sorted_words {
            let t = word.timing;
            if t.start >= t.end {
                continue;
            }
            if t.end <= prefix {
                confirmed_indexed.push((orig_idx, word.word.as_str()));
                continue;
            }
            while let Some(p) = merged.get(m_idx) {
                if p.end <= t.start {
                    m_idx += 1;
                } else {
                    break;
                }
            }
            if let Some(p) = merged.get(m_idx)
                && p.start <= t.start
                && t.end <= p.end
            {
                possible_indexed.push((
                    orig_idx,
                    PossibleWord {
                        word: word.clone(),
                        certainty: "partial",
                    },
                ));
            }
        }
        confirmed_indexed.sort_unstable_by_key(|(idx, _)| *idx);
        confirmed_indexed
            .into_iter()
            .map(|(_, text)| text)
            .collect::<Vec<_>>()
            .join(" ")
    });
    possible_indexed.sort_unstable_by_key(|(idx, _)| *idx);
    let possible = possible_indexed.into_iter().map(|(_, w)| w).collect();
    Playout {
        union_played_ms: union,
        contiguous_prefix_ms: prefix,
        unknown_gap_ms: end - union,
        unplayed_tail_ms: total_duration_ms.map(|d| d - end),
        heard_transcript: transcript,
        heard_certainty: if words.is_some() {
            "confirmed_prefix"
        } else {
            "unknown"
        },
        possibly_heard: possible,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    #[test]
    fn golden_vectors() -> Result<(), Box<dyn std::error::Error>> {
        let vectors: Value = serde_json::from_str(VECTORS)?;
        let case = vectors.get("utterance_finalize_case").ok_or("case")?;
        let segments = case["segments"].as_array().ok_or("segments")?;
        let triples_in: Vec<(String, u64, String)> = segments
            .iter()
            .filter_map(|s| {
                Some((
                    s.get("segment_id")?.as_str()?.to_owned(),
                    s.get("position")?.as_u64()?,
                    s.get("text")?.as_str()?.to_owned(),
                ))
            })
            .collect();
        let finalized = finalize_segments(&triples_in)?;
        assert_eq!(finalized.joined_text, case["expected_joined_text"]);
        assert_eq!(case["expected_utf8_bytes"], finalized.joined_text.len());
        assert_eq!(
            case["expected_code_points"],
            finalized.joined_text.chars().count()
        );
        assert_eq!(case["expected_segments_canon"], finalized.segments_canon);
        assert_eq!(case["expected_segments_digest"], finalized.segments_digest);
        assert_eq!(case["expected_hash_profile"], "rfc8785-v1");
        for name in [
            "playout_interrupted_known_duration",
            "playout_interrupted_streaming_unknown_duration",
        ] {
            let v = vectors.get(name).ok_or(name)?;
            let portions: Vec<Portion> = serde_json::from_value(v["raw_portions"].clone())?;
            let end = v["interrupted_at_ms"].as_u64().ok_or("end")?;
            let total = v["total_duration_ms"].as_u64();
            let expected = &v["expected"];
            let actual = json!(project(&portions, end, total, None));
            for key in [
                "union_played_ms",
                "contiguous_prefix_ms",
                "unknown_gap_ms",
                "unplayed_tail_ms",
            ] {
                assert_eq!(actual.get(key), expected.get(key));
            }
            if let Some(display) = v["display_text"].as_str() {
                assert_eq!(v["display_utf8_bytes"], display.len());
                assert_eq!(v["display_code_points"], display.chars().count());
                assert_eq!(v["display_utf16_units"], display.encode_utf16().count());
                let example = &expected["with_word_map_example"];
                let words: Vec<Word> = serde_json::from_value(example["words"].clone())?;
                let mapped = json!(project(&portions, end, total, Some(&words)));
                for key in ["heard_transcript", "heard_certainty"] {
                    assert_eq!(
                        actual.get(key),
                        expected.get("without_word_map").and_then(|w| w.get(key))
                    );
                    assert_eq!(mapped.get(key), example.get(key));
                }
                assert_eq!(mapped.get("possibly_heard"), example.get("possibly_heard"));
            }
        }
        Ok(())
    }

    #[test]
    fn overlapping_words_keep_order_and_two_pointer_correctness() {
        let portions = [
            Portion { start: 0, end: 50 },
            Portion {
                start: 100,
                end: 300,
            },
        ];
        let words = [
            Word {
                word: "outer".into(),
                timing: Portion {
                    start: 100,
                    end: 300,
                },
            },
            Word {
                word: "inner".into(),
                timing: Portion {
                    start: 150,
                    end: 180,
                },
            },
        ];
        let out = project(&portions, 400, Some(500), Some(&words));
        let names: Vec<&str> = out
            .possibly_heard
            .iter()
            .map(|p| p.word.word.as_str())
            .collect();
        assert_eq!(names, vec!["outer", "inner"]);
    }

    const VECTORS: &str = r#"
{
  "schema_version": "loqum.golden_vectors.voice_v1.v1",
  "utterance_finalize_case": {
    "input_key": "in_7",
    "segments": [
      { "segment_id": "seg_01", "position": 0, "text": "да", "start_ms": 0, "end_ms": 210 },
      { "segment_id": "seg_02", "position": 1, "text": "да", "start_ms": 260, "end_ms": 480 }
    ],
    "expected_joined_text": "да да",
    "expected_utf8_bytes": 9,
    "expected_code_points": 5,
    "expected_segments_canon": "[[\"seg_01\",0,\"да\"],[\"seg_02\",1,\"да\"]]",
    "expected_segments_digest": "sha-256:aea308e9b05f5f897bd34af6e1499514a7eeb9a3b5e78f6251eb734bbbf5c76e",
    "expected_hash_profile": "rfc8785-v1"
  },
  "playout_interrupted_known_duration": {
    "display_text": "Сравни ½ и ⅓ 🔎",
    "display_utf8_bytes": 27,
    "display_code_points": 14,
    "display_utf16_units": 15,
    "total_duration_ms": 1200,
    "interrupted_at_ms": 730,
    "raw_portions": [
      { "start": 0, "end": 200 },
      { "start": 500, "end": 730 },
      { "start": 0, "end": 200 }
    ],
    "expected": {
      "union_played_ms": 430,
      "contiguous_prefix_ms": 200,
      "unknown_gap_ms": 300,
      "unplayed_tail_ms": 470,
      "without_word_map": { "heard_transcript": null, "heard_certainty": "unknown" },
      "with_word_map_example": {
        "words": [
          { "word": "Сравни", "start": 0, "end": 190 },
          { "word": "одну", "start": 210, "end": 490 },
          { "word": "вторую", "start": 510, "end": 720 }
        ],
        "heard_transcript": "Сравни",
        "heard_certainty": "confirmed_prefix",
        "possibly_heard": [
          { "word": "вторую", "start": 510, "end": 720, "certainty": "partial" }
        ]
      }
    }
  },
  "playout_interrupted_streaming_unknown_duration": {
    "total_duration_ms": null,
    "interrupted_at_ms": 730,
    "raw_portions": [
      { "start": 0, "end": 200 },
      { "start": 500, "end": 730 }
    ],
    "expected": {
      "union_played_ms": 430,
      "contiguous_prefix_ms": 200,
      "unknown_gap_ms": 300,
      "unplayed_tail_ms": null
    }
  }
}
"#;
}

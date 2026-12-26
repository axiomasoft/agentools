//! Response-relative millisecond intervals and verified word attribution.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
#[allow(missing_docs)]
pub struct Portion {
    pub start: u64,
    pub end: u64,
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[allow(missing_docs)]
pub struct Word {
    pub word: String,
    #[serde(flatten)]
    pub timing: Portion,
}
#[derive(Debug, Serialize)]
#[allow(missing_docs)]
pub struct PossibleWord {
    #[serde(flatten)]
    pub word: Word,
    pub certainty: &'static str,
}
#[derive(Debug, Serialize)]
#[allow(missing_docs)]
pub struct Playout {
    pub union_played_ms: u64,
    pub contiguous_prefix_ms: u64,
    pub unknown_gap_ms: u64,
    pub unplayed_tail_ms: Option<u64>,
    pub heard_transcript: Option<String>,
    pub heard_certainty: &'static str,
    pub possibly_heard: Vec<PossibleWord>,
}

/// Merge half-open portions, clipping at interruption. Only pass verified word maps.
pub fn project(
    raw: &[Portion],
    interrupted_at_ms: u64,
    total_duration_ms: Option<u64>,
    words: Option<&[Word]>,
) -> Playout {
    let end = interrupted_at_ms.min(total_duration_ms.unwrap_or(u64::MAX));
    let mut portions = raw.to_vec();
    portions.sort_unstable_by_key(|p| p.start);
    let mut merged: Vec<Portion> = vec![];
    for mut p in portions {
        p.end = p.end.min(end);
        if p.start >= p.end {
            continue;
        }
        if let Some(last) = merged.last_mut()
            && p.start <= last.end
        {
            last.end = last.end.max(p.end)
        } else {
            merged.push(p)
        }
    }
    let union = merged.iter().map(|p| p.end - p.start).sum::<u64>();
    let prefix = merged.first().filter(|p| p.start == 0).map_or(0, |p| p.end);
    let mut possible = vec![];
    let transcript = words.map(|words| {
        let mut confirmed = vec![];
        for word in words {
            let t = word.timing;
            if t.start >= t.end {
                continue;
            }
            if t.end <= prefix {
                confirmed.push(word.word.as_str())
            } else if merged.iter().any(|p| p.start <= t.start && t.end <= p.end) {
                possible.push(PossibleWord {
                    word: word.clone(),
                    certainty: "partial",
                });
            }
        }
        confirmed.join(" ")
    });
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
    use agentools_core::{hash::digest, jcs::canonicalize};
    use serde_json::{Value, json};
    #[test]
    fn golden_vectors() -> Result<(), Box<dyn std::error::Error>> {
        let vectors: Value = serde_json::from_str(VECTORS)?;
        let case = vectors.get("utterance_finalize_case").ok_or("case")?;
        let segments = case["segments"].as_array().ok_or("segments")?;
        let text = segments
            .iter()
            .filter_map(|s| s["text"].as_str())
            .collect::<Vec<_>>()
            .join(" ");
        assert_eq!(text, case["expected_joined_text"]);
        assert_eq!(case["expected_utf8_bytes"], text.len());
        assert_eq!(case["expected_code_points"], text.chars().count());
        let triples = segments
            .iter()
            .map(|s| json!([s["segment_id"], s["position"], s["text"]]))
            .collect();
        let canon = canonicalize(&Value::Array(triples))?;
        assert_eq!(case["expected_segments_canon"], canon);
        assert_eq!(case["expected_segments_digest"], digest(canon));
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
    const VECTORS: &str = r#"
{
  "schema_version": "loqum.golden_vectors.voice_v1.v1",
  "utterance_finalize_case": {
    "input_key": "in_7",
    "segments": [
      {
        "segment_id": "seg_01",
        "position": 0,
        "text": "да",
        "start_ms": 0,
        "end_ms": 210
      },
      {
        "segment_id": "seg_02",
        "position": 1,
        "text": "да",
        "start_ms": 260,
        "end_ms": 480
      }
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
      {
        "start": 0,
        "end": 200
      },
      {
        "start": 500,
        "end": 730
      },
      {
        "start": 0,
        "end": 200
      }
    ],
    "expected": {
      "union_played_ms": 430,
      "contiguous_prefix_ms": 200,
      "unknown_gap_ms": 300,
      "unplayed_tail_ms": 470,
      "without_word_map": {
        "heard_transcript": null,
        "heard_certainty": "unknown"
      },
      "with_word_map_example": {
        "words": [
          {
            "word": "Сравни",
            "start": 0,
            "end": 190
          },
          {
            "word": "одну",
            "start": 210,
            "end": 490
          },
          {
            "word": "вторую",
            "start": 510,
            "end": 720
          }
        ],
        "heard_transcript": "Сравни",
        "heard_certainty": "confirmed_prefix",
        "possibly_heard": [
          {
            "word": "вторую",
            "start": 510,
            "end": 720,
            "certainty": "partial"
          }
        ]
      }
    }
  },
  "playout_interrupted_streaming_unknown_duration": {
    "total_duration_ms": null,
    "interrupted_at_ms": 730,
    "raw_portions": [
      {
        "start": 0,
        "end": 200
      },
      {
        "start": 500,
        "end": 730
      }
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

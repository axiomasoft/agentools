//! Cached voice/1 JSON Schema validation and iterative payload normalization.
use super::{Error, Result};
use jsonschema::Validator;
use serde_json::{Value, json};
use std::{collections::HashMap, sync::OnceLock};

const SCHEMA_JSON: &str = include_str!("../../schema/voice-v1-contract.schema.json");
const MAX_DEPTH: usize = 64;

const COMPILED_DEFS: &[&str] = &[
    "CapabilitiesResponse",
    "UtteranceOpenRequest",
    "UtteranceFinalizeRequest",
    "SpeakRequest",
    "InteractiveAckRequest",
    "UsageReceipt",
];

/// Product-specific keys forbidden on the neutral voice/1 wire contract.
pub const FORBIDDEN_PRODUCT_KEYS: &[&str] = &[
    "school_id",
    "student_id",
    "teacher_id",
    "class_id",
    "lesson_id",
    "course_id",
    "grade_id",
    "homework_id",
    "curriculum_id",
];

fn validators() -> Option<&'static HashMap<&'static str, Validator>> {
    static CACHE: OnceLock<Option<HashMap<&'static str, Validator>>> = OnceLock::new();
    CACHE
        .get_or_init(|| {
            let root: Value = serde_json::from_str(SCHEMA_JSON).ok()?;
            let defs = root.get("$defs")?;
            let mut map = HashMap::with_capacity(COMPILED_DEFS.len());
            for &name in COMPILED_DEFS {
                let contract = json!({ "$defs": defs, "$ref": format!("#/$defs/{name}") });
                let compiled = jsonschema::validator_for(&contract).ok()?;
                map.insert(name, compiled);
            }
            Some(map)
        })
        .as_ref()
}

/// Validate `body` against the pre-compiled JSON Schema definition `name`.
pub(crate) fn validate(name: &'static str, body: &Value) -> Result<()> {
    let validator = validators()
        .and_then(|map| map.get(name))
        .ok_or(Error::Invalid(name))?;
    if !validator.is_valid(body) {
        return Err(Error::Invalid(name));
    }
    Ok(())
}

/// Iteratively reject forbidden product-specific fields up to depth 64.
pub fn assert_no_product_fields(root: &Value) -> Result<()> {
    let mut stack = vec![(root, 0usize)];
    while let Some((value, depth)) = stack.pop() {
        if depth > MAX_DEPTH {
            return Err(Error::Invalid("depth"));
        }
        match value {
            Value::Object(map) => {
                for (k, v) in map {
                    let lower = k.to_ascii_lowercase();
                    if FORBIDDEN_PRODUCT_KEYS.contains(&lower.as_str()) {
                        return Err(Error::Invalid("product_field"));
                    }
                    stack.push((v, depth + 1));
                }
            }
            Value::Array(items) => {
                for item in items {
                    stack.push((item, depth + 1));
                }
            }
            _ => {}
        }
    }
    Ok(())
}

/// Iteratively normalize unknown `close_reason`/`closure_reason` enums to
/// `terminal_unknown` (bounded depth 64).
pub fn normalize_closures(root: &mut Value) {
    let mut stack = vec![(root, 0usize)];
    while let Some((value, depth)) = stack.pop() {
        if depth > MAX_DEPTH {
            continue;
        }
        match value {
            Value::Array(events) => {
                for item in events {
                    stack.push((item, depth + 1));
                }
            }
            Value::Object(object) => {
                for (key, field) in object {
                    if matches!(key.as_str(), "close_reason" | "closure_reason") {
                        if let Some(reason) = field.as_str()
                            && !matches!(
                                reason,
                                "source_revoked"
                                    | "response_superseded"
                                    | "session_closed"
                                    | "consent_withdrawn"
                                    | "media_reset"
                                    | "stream_timeout"
                                    | "reaped"
                                    | "superseded"
                            )
                        {
                            *field = json!("terminal_unknown");
                        }
                    } else {
                        stack.push((field, depth + 1));
                    }
                }
            }
            _ => {}
        }
    }
}

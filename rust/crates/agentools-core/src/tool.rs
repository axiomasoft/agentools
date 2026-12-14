//! Portable tool descriptors and deterministic fingerprints.
use crate::{hash::digest, jcs};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value, json};

/// Declared effect class owned by the tool provider.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SideEffect {
    Read,
    Draft,
    Write,
    Irreversible,
    #[serde(untagged)]
    Extension(String),
}

/// MCP annotations are required hints, never authorization.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Annotations {
    pub read_only_hint: bool,
    pub destructive_hint: bool,
    pub idempotent_hint: bool,
    pub open_world_hint: bool,
}

// Optional wire members may be absent, but null is not an alias for absence.
fn present<'de, D: Deserializer<'de>, T: Deserialize<'de>>(d: D) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

/// TLP-12 action data. Preserve extension members as part of the digest.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActionProfile {
    pub side_effect: SideEffect,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub confirmation: Option<String>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub idempotent_commit: Option<bool>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub permissions_hint: Option<Vec<String>>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub content_origin: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

fn alphanumeric(b: u8) -> bool {
    b.is_ascii_lowercase() || b.is_ascii_digit()
}

fn extension(value: &str) -> bool {
    value.split_once('.').is_some_and(|(prefix, suffix)| {
        prefix
            .as_bytes()
            .first()
            .is_some_and(u8::is_ascii_lowercase)
            && prefix.bytes().all(alphanumeric)
            && !suffix.is_empty()
            && suffix.bytes().all(|b| alphanumeric(b) || b == b'_')
    })
}

impl ActionProfile {
    /// Unknown effects require a gate. Explicit confirmation may only strengthen it.
    pub fn requires_confirmation(&self) -> bool {
        !matches!(self.side_effect, SideEffect::Read | SideEffect::Draft)
            || matches!(
                self.confirmation.as_deref(),
                Some("confirm" | "double_confirm")
            )
    }

    fn validate(&self, hints: &Annotations) -> Result<(), &'static str> {
        let expected = match &self.side_effect {
            SideEffect::Read => Some((true, false)),
            SideEffect::Draft | SideEffect::Write => Some((false, false)),
            SideEffect::Irreversible => Some((false, true)),
            SideEffect::Extension(name) if extension(name) => None,
            SideEffect::Extension(_) => return Err("invalid_descriptor"),
        };
        if expected.is_some_and(|pair| pair != (hints.read_only_hint, hints.destructive_hint)) {
            return Err("inconsistent_annotations");
        }
        match self.confirmation.as_deref() {
            None | Some("confirm" | "double_confirm") => {}
            Some("none") if !self.requires_confirmation() => {}
            Some(value) if extension(value) => {}
            _ => return Err("invalid_descriptor"),
        }
        if self
            .content_origin
            .as_deref()
            .is_some_and(|s| s != "untrusted_external" && !extension(s))
        {
            return Err("invalid_descriptor");
        }
        Ok(())
    }
}

/// Other vendors' metadata is outside the action profile.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolMeta {
    #[serde(rename = "dev.agentools/action")]
    pub action: ActionProfile,
    #[serde(flatten)]
    pub other: Map<String, Value>,
}

/// Static MCP tool contract.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ToolDescriptor {
    pub name: String,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub title: Option<String>,
    pub description: String,
    pub input_schema: Value,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub output_schema: Option<Map<String, Value>>,
    pub annotations: Annotations,
    #[serde(rename = "_meta")]
    pub meta: ToolMeta,
}

impl ToolDescriptor {
    /// Check the binding and reject contradictory hints.
    pub fn validate(&self) -> Result<(), &'static str> {
        if self.name.len() > 64
            || !self
                .name
                .as_bytes()
                .first()
                .is_some_and(u8::is_ascii_lowercase)
            || !self.name.contains('_')
            || !self
                .name
                .split('_')
                .all(|part| !part.is_empty() && part.bytes().all(alphanumeric))
        {
            return Err("invalid_descriptor");
        }
        let mut lines = self.description.split('\n');
        for prefix in [
            "Purpose: ",
            "Call when: ",
            "Required arguments: ",
            "Example: ",
        ] {
            let body = lines.next().and_then(|line| line.strip_prefix(prefix));
            if body.is_none_or(|s| s.trim().is_empty() || s.contains('\r')) {
                return Err("invalid_descriptor");
            }
        }
        if lines.next().is_some() {
            return Err("invalid_descriptor");
        }
        if self.input_schema["type"] != "object"
            || self
                .output_schema
                .as_ref()
                .is_some_and(|schema| schema.get("type").and_then(Value::as_str) != Some("object"))
        {
            return Err("invalid_schema");
        }
        self.meta.action.validate(&self.annotations)
    }
}

/// TLP-18..21 bind the invocation contract, excluding display and policy hints.
pub fn descriptor_digest(tool: &ToolDescriptor) -> Result<String, &'static str> {
    tool.validate()?;
    let mut value = json!({
        "name": tool.name,
        "description": tool.description,
        "inputSchema": tool.input_schema,
        "extension": tool.meta.action,
    });
    if let Some(schema) = &tool.output_schema {
        value["outputSchema"] = Value::Object(schema.clone());
    }
    Ok(digest(
        jcs::canonicalize(&value).map_err(|_| "invalid_descriptor")?,
    ))
}

//! Portable tool descriptors and deterministic fingerprints.
use crate::{
    hash::digest,
    jcs,
    validate::{alphanumeric, extension},
};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value, json};
use thiserror::Error;

/// Typed validation errors for [`ToolDescriptor`] and [`descriptor_digest`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum ToolError {
    /// Descriptor name, description, or action profile is malformed.
    #[error("invalid_descriptor")]
    InvalidDescriptor,
    /// Input or output JSON schema does not declare `"type": "object"`.
    #[error("invalid_schema")]
    InvalidSchema,
    /// MCP annotation hints contradict `dev.agentools/action.side_effect`.
    #[error("inconsistent_annotations")]
    InconsistentAnnotations,
}

/// Declared effect class owned by the tool provider.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SideEffect {
    /// Pure read without state mutation.
    Read,
    /// Creates or modifies a reversible draft.
    Draft,
    /// Commits a persistent state mutation.
    Write,
    /// Performs an irreversible external side effect.
    Irreversible,
    /// Vendor extension class (`vendor.name`).
    #[serde(untagged)]
    Extension(String),
}

/// MCP annotations are required hints, never authorization.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Annotations {
    /// True when the tool performs no state mutation.
    pub read_only_hint: bool,
    /// True when the tool may perform destructive or irreversible actions.
    pub destructive_hint: bool,
    /// True when repeating identical calls is idempotent.
    pub idempotent_hint: bool,
    /// True when the tool interacts with external open-world entities.
    pub open_world_hint: bool,
}

// Optional wire members may be absent, but null is not an alias for absence.
fn present<'de, D: Deserializer<'de>, T: Deserialize<'de>>(d: D) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

/// TLP-12 action data. Preserve extension members as part of the digest.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActionProfile {
    /// Declared effect class.
    pub side_effect: SideEffect,
    /// Confirmation policy (`none`, `confirm`, `double_confirm`, or extension).
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub confirmation: Option<String>,
    /// True when commit execution guarantees idempotency.
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub idempotent_commit: Option<bool>,
    /// Informational permission hints (never authorization).
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub permissions_hint: Option<Vec<String>>,
    /// Declared origin of tool output content.
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub content_origin: Option<String>,
    /// Preserved extension fields hashed into the descriptor digest.
    #[serde(flatten)]
    pub extra: Map<String, Value>,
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

    fn validate(&self, hints: &Annotations) -> Result<(), ToolError> {
        let expected = match &self.side_effect {
            SideEffect::Read => Some((true, false)),
            SideEffect::Draft | SideEffect::Write => Some((false, false)),
            SideEffect::Irreversible => Some((false, true)),
            SideEffect::Extension(name) if extension(name) => None,
            SideEffect::Extension(_) => return Err(ToolError::InvalidDescriptor),
        };
        if expected.is_some_and(|pair| pair != (hints.read_only_hint, hints.destructive_hint)) {
            return Err(ToolError::InconsistentAnnotations);
        }
        match self.confirmation.as_deref() {
            None | Some("confirm" | "double_confirm") => {}
            Some("none") if !self.requires_confirmation() => {}
            Some(value) if extension(value) => {}
            _ => return Err(ToolError::InvalidDescriptor),
        }
        if self
            .content_origin
            .as_deref()
            .is_some_and(|s| s != "untrusted_external" && !extension(s))
        {
            return Err(ToolError::InvalidDescriptor);
        }
        Ok(())
    }
}

/// Other vendors' metadata is outside the action profile.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolMeta {
    /// AgenTools action profile under `dev.agentools/action`.
    #[serde(rename = "dev.agentools/action")]
    pub action: ActionProfile,
    /// Uninterpreted third-party metadata entries.
    #[serde(flatten)]
    pub other: Map<String, Value>,
}

/// Static MCP tool contract.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ToolDescriptor {
    /// Unique underscore-separated lowercase tool name.
    pub name: String,
    /// Optional human-readable display title.
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub title: Option<String>,
    /// Four-line structured description (`Purpose:`, `Call when:`, `Required arguments:`, `Example:`).
    pub description: String,
    /// JSON Schema object describing invocation arguments.
    pub input_schema: Value,
    /// Optional JSON Schema object describing tool output.
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub output_schema: Option<Map<String, Value>>,
    /// Required MCP hint annotations.
    pub annotations: Annotations,
    /// Tool metadata including `dev.agentools/action`.
    #[serde(rename = "_meta")]
    pub meta: ToolMeta,
}

impl ToolDescriptor {
    /// Check the binding and reject contradictory hints.
    pub fn validate(&self) -> Result<(), ToolError> {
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
            return Err(ToolError::InvalidDescriptor);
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
                return Err(ToolError::InvalidDescriptor);
            }
        }
        if lines.next().is_some() {
            return Err(ToolError::InvalidDescriptor);
        }
        if self.input_schema.get("type").and_then(Value::as_str) != Some("object")
            || self
                .output_schema
                .as_ref()
                .is_some_and(|schema| schema.get("type").and_then(Value::as_str) != Some("object"))
        {
            return Err(ToolError::InvalidSchema);
        }
        self.meta.action.validate(&self.annotations)
    }
}

/// TLP-18..21 bind the invocation contract, excluding display and policy hints.
pub fn descriptor_digest(tool: &ToolDescriptor) -> Result<String, ToolError> {
    tool.validate()?;
    let mut value = json!({
        "name": tool.name,
        "description": tool.description,
        "inputSchema": tool.input_schema,
        "extension": tool.meta.action,
    });
    if let (Some(schema), Some(map)) = (&tool.output_schema, value.as_object_mut()) {
        map.insert("outputSchema".into(), Value::Object(schema.clone()));
    }
    Ok(digest(
        jcs::canonicalize(&value).map_err(|_| ToolError::InvalidDescriptor)?,
    ))
}

//! Portable tool descriptors and deterministic fingerprints.
use crate::{bot_spec::tool_name, hash::digest, jcs};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Declared effect class owned by the tool provider.
#[allow(missing_docs)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SideEffect {
    ReadOnly,
    Reversible,
    Irreversible,
}

/// MCP annotations are hints, never authorization.
#[allow(missing_docs)]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Annotations {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub read_only_hint: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub destructive_hint: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub idempotent_hint: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub open_world_hint: Option<bool>,
}
/// Static tool contract. Input and output must be object schemas.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ToolDescriptor {
    pub name: String,
    pub description: String,
    #[serde(rename = "inputSchema")]
    pub input_schema: Value,
    #[serde(rename = "outputSchema")]
    pub output_schema: Value,
    pub side_effect: SideEffect,
    pub annotations: Annotations,
}
impl ToolDescriptor {
    /// Check the binding and reject contradictory hints.
    pub fn validate(&self) -> Result<(), &'static str> {
        if !tool_name(&self.name) || self.description.trim().is_empty() {
            return Err("invalid_descriptor");
        }
        for schema in [&self.input_schema, &self.output_schema] {
            if schema["type"] != "object" || schema["additionalProperties"] != false {
                return Err("invalid_schema");
            }
        }
        let read = self.side_effect == SideEffect::ReadOnly;
        if self.annotations.read_only_hint.is_some_and(|v| v != read)
            || (read && self.annotations.destructive_hint == Some(true))
        {
            return Err("inconsistent_annotations");
        }
        Ok(())
    }
}
/// Compute the digest of the complete validated wire descriptor.
pub fn descriptor_digest(tool: &ToolDescriptor) -> Result<String, &'static str> {
    tool.validate()?;
    let value = serde_json::to_value(tool).map_err(|_| "invalid_descriptor")?;
    Ok(digest(
        jcs::canonicalize(&value).map_err(|_| "invalid_descriptor")?,
    ))
}

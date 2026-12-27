//! Strict bot specification and immutable compiled settings.
use crate::validate::{name, tool_name, unique};
use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Typed validation error for [`BotSpec`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum BotSpecError {
    /// Invalid schema version, bot name, or revision.
    #[error("bot")]
    Bot,
    /// Invalid BCP-47 locale tag (`xx` or `xx-YY`).
    #[error("locale")]
    Locale,
    /// Invalid instructions reference.
    #[error("instructions_ref")]
    InstructionsRef,
    /// Invalid or duplicate tool name list.
    #[error("tools")]
    Tools,
    /// Invalid model identifier.
    #[error("model")]
    Model,
    /// Unsupported history backend.
    #[error("history")]
    History,
    /// Invalid voice plugin identifier.
    #[error("voice_plugin")]
    VoicePlugin,
    /// Limit value outside schema bounds.
    #[error("limits")]
    Limits,
    /// Invalid or duplicate guard list.
    #[error("guards")]
    Guards,
    /// Invalid, empty, or duplicate output list.
    #[error("output")]
    Output,
}

fn steps() -> u32 {
    4
}
fn wall() -> u32 {
    30000
}
fn context() -> u32 {
    8192
}
fn reserved() -> u32 {
    1024
}

/// Limits with the schema's defaults for omitted optional fields.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Limits {
    /// Maximum model invocations per turn.
    pub model_calls: u32,
    /// Maximum tool invocations per turn.
    pub tool_calls: u32,
    /// Maximum reasoning steps per turn.
    #[serde(default = "steps")]
    pub max_steps: u32,
    /// Maximum wall-clock duration in milliseconds.
    #[serde(default = "wall")]
    pub max_wall_ms: u32,
    /// Maximum input context token budget.
    #[serde(default = "context")]
    pub max_context_tokens: u32,
    /// Tokens reserved for model output generation.
    #[serde(default = "reserved")]
    pub reserved_output_tokens: u32,
}

/// Declarative host bindings, validated by [`BotSpec::compile`].
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BotSpec {
    /// Schema identifier (`agentools.bot_spec.v1`).
    pub schema_version: String,
    /// Bot identifier.
    pub bot: String,
    /// Monotonic bot configuration revision.
    pub revision: u64,
    /// Default locale (`xx` or `xx-YY`).
    pub locale: String,
    /// Host-owned instructions reference.
    pub instructions_ref: String,
    /// Allowed namespaced tool names.
    pub tools: Vec<String>,
    /// Target model identifier.
    pub model: String,
    /// History backend (`local`, `chatom`, or `host_custom`).
    pub history: String,
    /// Optional voice plugin identifier (`voice.<name>`).
    pub voice_plugin: Option<String>,
    /// Execution resource limits.
    pub limits: Limits,
    /// Required policy/billing/visibility guards.
    #[serde(default)]
    pub guards: Vec<String>,
    /// Permitted output modalities.
    pub output: Vec<String>,
}

/// Only a validated specification can be compiled.
#[derive(Clone, Debug)]
pub struct CompiledBotSpec(BotSpec);

impl CompiledBotSpec {
    /// Immutable validated settings.
    pub fn spec(&self) -> &BotSpec {
        &self.0
    }
}

impl BotSpec {
    /// Validate all field constraints of `agentools.bot_spec.v1`.
    pub fn validate(&self) -> Result<(), BotSpecError> {
        let l = &self.limits;
        let locale = self.locale.as_bytes();
        let valid_locale = match locale {
            [a, b] => a.is_ascii_lowercase() && b.is_ascii_lowercase(),
            [a, b, b'-', c, d] => {
                a.is_ascii_lowercase()
                    && b.is_ascii_lowercase()
                    && c.is_ascii_uppercase()
                    && d.is_ascii_uppercase()
            }
            _ => false,
        };
        if self.schema_version != "agentools.bot_spec.v1"
            || !name(&self.bot, 1, 64, b"_-")
            || !(1..=crate::jcs::MAX_INT).contains(&self.revision)
        {
            return Err(BotSpecError::Bot);
        }
        if !valid_locale {
            return Err(BotSpecError::Locale);
        }
        if !(1..=128).contains(&self.instructions_ref.len())
            || !self
                .instructions_ref
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._:/-".contains(&b))
        {
            return Err(BotSpecError::InstructionsRef);
        }
        if self.tools.len() > 128
            || !unique(&self.tools)
            || !self.tools.iter().all(|s| tool_name(s))
        {
            return Err(BotSpecError::Tools);
        }
        if self.model.len() > 128
            || !self
                .model
                .starts_with(|c: char| c.is_ascii_lowercase() || c.is_ascii_digit())
            || !self
                .model
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"._:/-".contains(&b))
        {
            return Err(BotSpecError::Model);
        }
        if !matches!(self.history.as_str(), "local" | "chatom" | "host_custom") {
            return Err(BotSpecError::History);
        }
        if self.voice_plugin.as_ref().is_some_and(|s| {
            !s.strip_prefix("voice.")
                .is_some_and(|v| name(v, 1, 48, b"_-"))
        }) {
            return Err(BotSpecError::VoicePlugin);
        }
        if !(1..=32).contains(&l.model_calls)
            || l.tool_calls > 64
            || !(1..=64).contains(&l.max_steps)
            || !(1000..=300000).contains(&l.max_wall_ms)
            || !(256..=200000).contains(&l.max_context_tokens)
            || !(64..=32768).contains(&l.reserved_output_tokens)
        {
            return Err(BotSpecError::Limits);
        }
        if !unique(&self.guards)
            || !self.guards.iter().all(|s| {
                matches!(
                    s.as_str(),
                    "policy" | "socratic" | "billing" | "source_visibility"
                )
            })
        {
            return Err(BotSpecError::Guards);
        }
        if self.output.is_empty()
            || !unique(&self.output)
            || !self.output.iter().all(|s| {
                matches!(
                    s.as_str(),
                    "text" | "source_ref" | "structured_card" | "voice_plan"
                )
            })
        {
            return Err(BotSpecError::Output);
        }
        Ok(())
    }

    /// Check the specification before exposing it to a host.
    pub fn compile(self) -> Result<CompiledBotSpec, BotSpecError> {
        self.validate()?;
        Ok(CompiledBotSpec(self))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn strict_schema_and_defaults() -> Result<(), serde_json::Error> {
        let mut raw = json!({"schema_version":"agentools.bot_spec.v1","bot":"demo","revision":1,
            "locale":"en-GB","instructions_ref":"host:1","tools":["demo.read"],"model":"local",
            "history":"local","limits":{"model_calls":1,"tool_calls":0},"output":["text"]});
        let mut spec: BotSpec = serde_json::from_value(raw.clone())?;
        assert!(spec.validate().is_ok());
        assert_eq!(spec.limits.max_steps, 4);
        spec.tools.push("demo.read".into());
        assert_eq!(spec.validate(), Err(BotSpecError::Tools));
        if let Some(limits) = raw
            .get_mut("limits")
            .and_then(serde_json::Value::as_object_mut)
        {
            limits.insert("extra".into(), json!(true));
        }
        assert!(serde_json::from_value::<BotSpec>(raw).is_err());
        Ok(())
    }
}

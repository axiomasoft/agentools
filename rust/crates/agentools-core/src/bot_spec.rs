//! Strict bot specification and immutable compiled settings.
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

pub(crate) fn unique(items: &[String]) -> bool {
    items.iter().collect::<BTreeSet<_>>().len() == items.len()
}
pub(crate) fn name(s: &str, min: usize, max: usize, extra: &[u8]) -> bool {
    (min..=max).contains(&s.len())
        && s.starts_with(|c: char| c.is_ascii_lowercase())
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || extra.contains(&b))
}
pub(crate) fn tool_name(s: &str) -> bool {
    name(s, 3, 64, b"._") && s.contains(['.', '_']) && s.split(['.', '_']).all(|p| !p.is_empty())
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
#[allow(missing_docs)]
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Limits {
    pub model_calls: u32,
    pub tool_calls: u32,
    #[serde(default = "steps")]
    pub max_steps: u32,
    #[serde(default = "wall")]
    pub max_wall_ms: u32,
    #[serde(default = "context")]
    pub max_context_tokens: u32,
    #[serde(default = "reserved")]
    pub reserved_output_tokens: u32,
}
/// Declarative host bindings, validated by compile.
#[allow(missing_docs)]
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BotSpec {
    pub schema_version: String,
    pub bot: String,
    pub revision: u64,
    pub locale: String,
    pub instructions_ref: String,
    pub tools: Vec<String>,
    pub model: String,
    pub history: String,
    pub voice_plugin: Option<String>,
    pub limits: Limits,
    #[serde(default)]
    pub guards: Vec<String>,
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
    /// Validate all field constraints of agentools.bot_spec.v1.
    pub fn validate(&self) -> Result<(), &'static str> {
        let l = &self.limits;
        let locale = self.locale.as_bytes();
        let lower = |b: &u8| b.is_ascii_lowercase();
        if self.schema_version != "agentools.bot_spec.v1"
            || !name(&self.bot, 1, 64, b"_-")
            || !(1..=crate::jcs::MAX_INT).contains(&self.revision)
        {
            return Err("bot");
        }
        if !(matches!(locale.len(), 2 | 5)
            && locale[..2].iter().all(lower)
            && (locale.len() == 2
                || locale[2] == b'-' && locale[3..].iter().all(u8::is_ascii_uppercase)))
        {
            return Err("locale");
        }
        if !(1..=128).contains(&self.instructions_ref.len())
            || !self
                .instructions_ref
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._:/-".contains(&b))
        {
            return Err("instructions_ref");
        }
        if self.tools.len() > 128
            || !unique(&self.tools)
            || !self.tools.iter().all(|s| tool_name(s))
        {
            return Err("tools");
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
            return Err("model");
        }
        if !matches!(self.history.as_str(), "local" | "chatom" | "host_custom") {
            return Err("history");
        }
        if self.voice_plugin.as_ref().is_some_and(|s| {
            !s.strip_prefix("voice.")
                .is_some_and(|v| name(v, 1, 48, b"_-"))
        }) {
            return Err("voice_plugin");
        }
        if !(1..=32).contains(&l.model_calls)
            || l.tool_calls > 64
            || !(1..=64).contains(&l.max_steps)
            || !(1000..=300000).contains(&l.max_wall_ms)
            || !(256..=200000).contains(&l.max_context_tokens)
            || !(64..=32768).contains(&l.reserved_output_tokens)
        {
            return Err("limits");
        }
        if !unique(&self.guards)
            || !self.guards.iter().all(|s| {
                matches!(
                    s.as_str(),
                    "policy" | "socratic" | "billing" | "source_visibility"
                )
            })
        {
            return Err("guards");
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
            return Err("output");
        }
        Ok(())
    }
    /// Check the specification before exposing it to a host.
    pub fn compile(self) -> Result<CompiledBotSpec, &'static str> {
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
        assert_eq!(spec.validate(), Err("tools"));
        raw["limits"]["extra"] = json!(true);
        assert!(serde_json::from_value::<BotSpec>(raw).is_err());
        Ok(())
    }
}

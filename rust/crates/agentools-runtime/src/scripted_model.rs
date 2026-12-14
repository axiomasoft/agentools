//! Explicit demo model.
use crate::model_port::*;
use serde_json::json;

/// Deterministic fractions demonstration.
pub struct ScriptedModel;
impl ModelPort for ScriptedModel {
    fn is_scripted(&self) -> bool {
        true
    }
    async fn call(&self, request: ModelCallRequest) -> ModelCallOutcome {
        let source = request
            .messages
            .iter()
            .find(|m| m["role"] == "tool" && m["name"] == "example.lookup");
        let mut parts =
            vec![json!({"type":"text","text":"1/2 = 3/6 and 1/3 = 2/6. Which is larger?"})];
        if let Some(message) = source {
            parts.push(json!({"type":"source_ref","ref":message["content"]["ref"]}));
        }
        ModelCallOutcome::Completed {
            parts,
            finish_reason: "stop".into(),
            provider_ref: "demo.fixed".into(),
            usage: Usage::Unknown,
        }
    }
}

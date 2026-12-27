//! Deterministic offline demo model.
use crate::model_port::*;
use serde_json::json;

/// Scripted local model returning a fixed comparison response.
pub struct ScriptedModel;

impl ModelPort for ScriptedModel {
    fn is_scripted(&self) -> bool {
        true
    }

    async fn call(&self, request: ModelCallRequest) -> ModelCallOutcome {
        let source = request.messages.iter().find(|m| {
            m.get("role").and_then(|v| v.as_str()) == Some("tool")
                && m.get("name").and_then(|v| v.as_str()) == Some("example.lookup")
        });
        let mut parts =
            vec![json!({"type":"text","text":"1/2 = 3/6 and 1/3 = 2/6. Which is larger?"})];
        if let Some(message) = source {
            let reference = message
                .get("content")
                .and_then(|c| c.get("ref"))
                .cloned()
                .unwrap_or(serde_json::Value::Null);
            parts.push(json!({"type":"source_ref","ref":reference}));
        }
        ModelCallOutcome::Completed {
            parts,
            finish_reason: "stop".into(),
            provider_ref: "demo.fixed".into(),
            usage: Usage::Unknown,
        }
    }
}

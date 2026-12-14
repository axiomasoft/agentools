//! C4 model boundary. One invocation consumes one fenced attempt.
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Serialize)]
#[allow(missing_docs)]
pub struct ModelLimits {
    pub ttfb_ms: u64,
    pub total_ms: u64,
    pub max_output_tokens: u32,
    pub max_cost_minor: u64,
}

#[derive(Debug, Serialize)]
#[allow(missing_docs)]
pub struct ModelCallRequest {
    pub attempt_id: String,
    pub content_version: String,
    pub route: String,
    pub data_region: String,
    pub messages: Vec<Value>,
    pub tools: Vec<String>,
    pub limits: ModelLimits,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub request_hash: String,
}

/// Provider-reported counters, preserved without estimating missing usage.
pub type UsageStats = serde_json::Map<String, Value>;
#[derive(Debug, Default, Deserialize, Serialize)]
#[allow(missing_docs)]
#[serde(untagged)]
pub enum Usage {
    Known(UsageStats),
    #[default]
    Unknown,
}

#[derive(Debug, Deserialize, Serialize)]
#[allow(missing_docs)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ModelCallOutcome {
    Completed {
        parts: Vec<Value>,
        finish_reason: String,
        provider_ref: String,
        #[serde(default)]
        usage: Usage,
    },
    RefusedBeforeSend {
        code: String,
    },
    UncertainAfterSend {
        cause: String,
    },
}

/// Hosts explicitly bind a model to a logical route.
pub trait ModelPort {
    /// No automatic retries or fallback.
    fn call(&self, request: ModelCallRequest) -> impl Future<Output = ModelCallOutcome>;
    /// Surface demo provenance to the host.
    fn is_scripted(&self) -> bool {
        false
    }
}

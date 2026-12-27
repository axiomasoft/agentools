//! C4 model and tool boundaries. One invocation consumes one fenced attempt.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

/// Resource limits applied to one physical model invocation.
#[derive(Debug, Serialize)]
pub struct ModelLimits {
    /// Maximum wait time for the first response byte/chunk.
    pub ttfb_ms: u64,
    /// Maximum total wall-clock duration.
    pub total_ms: u64,
    /// Maximum output tokens requested.
    pub max_output_tokens: u32,
    /// Maximum cost ceiling in minor currency units.
    pub max_cost_minor: u64,
}

/// Immutable outbound request payload bound to one fenced attempt.
#[derive(Debug, Serialize)]
pub struct ModelCallRequest {
    /// Fenced attempt identifier.
    pub attempt_id: String,
    /// Instructions/content version pin.
    pub content_version: String,
    /// Logical model route.
    pub route: String,
    /// Data residency region label.
    pub data_region: String,
    /// Frozen history and tool context messages.
    pub messages: Vec<Value>,
    /// Allowed tool names.
    pub tools: Vec<String>,
    /// Timeout and budget limits.
    pub limits: ModelLimits,
    /// Canonical request digest.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub request_hash: String,
}

/// Provider-reported counters, preserved without estimating missing usage.
pub type UsageStats = serde_json::Map<String, Value>;

/// Observed token/cost usage reported by a provider.
#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(untagged)]
pub enum Usage {
    /// Exact provider-reported usage map.
    Known(UsageStats),
    /// Usage could not be established.
    #[default]
    Unknown,
}

/// Result of a single physical model invocation.
#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ModelCallOutcome {
    /// Model finished normally with output parts.
    Completed {
        /// Response content parts.
        parts: Vec<Value>,
        /// Terminal finish reason.
        finish_reason: String,
        /// Provider request identifier.
        provider_ref: String,
        /// Reported usage facts.
        #[serde(default)]
        usage: Usage,
    },
    /// Call definitively failed prior to sending outbound bytes.
    RefusedBeforeSend {
        /// Stable refusal code.
        code: String,
    },
    /// Outcome could not be determined after sending bytes.
    UncertainAfterSend {
        /// Diagnostic cause.
        cause: String,
    },
}

/// Hosts explicitly bind a model to a logical route.
pub trait ModelPort {
    /// Invoke once with no automatic retries or fallback.
    fn call(&self, request: ModelCallRequest) -> impl Future<Output = ModelCallOutcome> + Send;
    /// Surface demo provenance to the host.
    fn is_scripted(&self) -> bool {
        false
    }
}

/// Deterministic host-owned tool dispatch port.
pub trait ToolPort {
    /// Returns true if `name` is registered.
    fn contains(&self, name: &str) -> bool;
    /// Invokes a registered read tool on `body`.
    fn call(&self, name: &str, body: &str) -> crate::Result<Value>;
}

impl ToolPort for BTreeMap<String, fn(&str) -> Value> {
    fn contains(&self, name: &str) -> bool {
        self.contains_key(name)
    }

    fn call(&self, name: &str, body: &str) -> crate::Result<Value> {
        let handler = self
            .get(name)
            .ok_or(crate::RuntimeError::InvalidConfig("unknown_tool"))?;
        Ok(handler(body))
    }
}

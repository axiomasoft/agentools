//! Single-turn local bot runtime.
pub mod history_port;
pub mod http_sse_model;
pub mod model_port;
pub mod orchestrator;
pub mod scripted_model;

use thiserror::Error;

/// Typed, `Send + Sync + 'static` runtime error retaining the underlying cause.
#[derive(Debug, Error)]
pub enum RuntimeError {
    /// Bot specification validation error.
    #[error(transparent)]
    Spec(#[from] agentools_core::bot_spec::BotSpecError),
    /// Canonicalization or strict JSON intake error.
    #[error(transparent)]
    Jcs(#[from] agentools_core::jcs::Error),
    /// Receipt/domain hashing error.
    #[error(transparent)]
    Hash(#[from] agentools_core::hash::HashError),
    /// Pure decider transition refusal.
    #[error(transparent)]
    Decision(#[from] agentools_core::decider::DecisionError),
    /// Local SQLite store error.
    #[error(transparent)]
    Store(#[from] agentools_store_sqlite::Error),
    /// Serialization error.
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    /// Filesystem or local I/O error.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// Outbound HTTP/SSE transport error.
    #[error(transparent)]
    Transport(#[from] reqwest::Error),
    /// Invalid runtime configuration, binding, or endpoint policy violation.
    #[error("{0}")]
    InvalidConfig(&'static str),
    /// Runtime execution or attempt settlement error.
    #[error("{0}")]
    Execution(String),
}

impl From<&'static str> for RuntimeError {
    fn from(value: &'static str) -> Self {
        Self::InvalidConfig(value)
    }
}

impl From<std::num::TryFromIntError> for RuntimeError {
    fn from(value: std::num::TryFromIntError) -> Self {
        Self::Execution(value.to_string())
    }
}

/// Runtime result type.
pub type Result<T> = std::result::Result<T, RuntimeError>;

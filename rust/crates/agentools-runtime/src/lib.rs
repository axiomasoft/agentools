//! Single-turn local bot runtime.
pub mod history_port;
pub mod http_sse_model;
pub mod model_port;
pub mod orchestrator;
pub mod scripted_model;

/// Errors retain the store, protocol or transport cause.
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

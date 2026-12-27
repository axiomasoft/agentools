//! Deterministic protocol types and pure state transitions for AgenTools v1.
#![forbid(unsafe_code)]

pub mod bot_spec;
pub mod decider;
pub mod hash;
#[cfg(any(feature = "hitl", test))]
pub mod hitl;
pub mod ids;
pub mod jcs;
pub mod lifecycle;
pub mod plugin;
pub mod tool;
pub(crate) mod validate;

pub use hash::HASH_DOMAIN_V1;
pub use ids::*;

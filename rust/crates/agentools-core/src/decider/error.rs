//! Stable decider rejection types.
use serde::{Deserialize, Serialize};
use std::fmt;

/// Deterministic refusal without any side effect.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionError {
    /// Stable rejection category.
    pub code: DecisionErrorCode,
    /// Phase in which the event was rejected.
    pub phase: &'static str,
}

impl fmt::Display for DecisionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} (phase={})", self.code, self.phase)
    }
}

impl std::error::Error for DecisionError {}

/// Stable rejection categories.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecisionErrorCode {
    /// Terminal turn states cannot transition further.
    TerminalStateImmutable,
    /// Event epoch is older than or does not match the current lease epoch.
    StaleEpoch,
    /// Event is invalid for the current turn phase.
    UnexpectedEventForPhase,
    /// An active fenced/unknown attempt conflicts with the requested operation.
    ActiveAttemptConflict,
    /// Budget reservation is required before dispatching or publishing.
    BudgetNotReserved,
    /// Guard is not declared by the active policy snapshot.
    RequiredGuardMissing,
    /// Approval decision grant version does not match the current grant.
    GrantVersionMismatch,
}

impl fmt::Display for DecisionErrorCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let label = match self {
            Self::TerminalStateImmutable => "terminal_state_immutable",
            Self::StaleEpoch => "stale_epoch",
            Self::UnexpectedEventForPhase => "unexpected_event_for_phase",
            Self::ActiveAttemptConflict => "active_attempt_conflict",
            Self::BudgetNotReserved => "budget_not_reserved",
            Self::RequiredGuardMissing => "required_guard_missing",
            Self::GrantVersionMismatch => "grant_version_mismatch",
        };
        f.write_str(label)
    }
}

//! Human decisions. Keep the decision ID across execution for receipt queries.
use crate::ids::AttemptId;
use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Typed errors for [`Proposal::transition`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum HitlError {
    /// Supplied authorization grant version does not match the recorded decision.
    #[error("grant_version_mismatch")]
    GrantVersionMismatch,
    /// Decision metadata is incomplete or invalid.
    #[error("invalid_decision")]
    InvalidDecision,
    /// Transition is not permitted from the current proposal state.
    #[error("unexpected_event_for_phase")]
    UnexpectedEventForPhase,
}

/// Durable proposal status.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum ProposalState {
    /// Awaiting a human decision.
    Open,
    /// Human decision recorded with its grant version.
    Decided {
        /// Owner decision identifier.
        decision_id: String,
        /// Outcome (`approve`, `reject`, or `revoke`).
        winner: String,
        /// Acting principal identifier.
        actor: String,
        /// Authorization grant version checked at execution and completion.
        grant_version: u64,
    },
    /// Approved proposal currently executing an attempt.
    Executing {
        /// Bound non-empty attempt identifier.
        attempt_id: AttemptId,
    },
    /// Proposal effect applied with a durable receipt hash.
    Applied {
        /// Non-empty receipt digest.
        receipt_hash: String,
    },
    /// Proposal rejected or revoked.
    Rejected,
    /// Proposal expired before execution.
    Expired,
    /// Proposal superseded by a newer draft.
    Superseded,
}

/// One proposal and its O7 lookup key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Proposal {
    state: ProposalState,
    decision_id: Option<String>,
    approved_grant_version: Option<u64>,
}

impl Default for Proposal {
    fn default() -> Self {
        Self {
            state: ProposalState::Open,
            decision_id: None,
            approved_grant_version: None,
        }
    }
}

impl Proposal {
    /// Inspect the current durable state.
    pub fn state(&self) -> &ProposalState {
        &self.state
    }

    /// Recover the current outcome by owner decision ID.
    pub fn query(&self, id: &str) -> Option<&ProposalState> {
        (self.decision_id.as_deref() == Some(id)).then_some(&self.state)
    }

    /// Validate authorization at decision, execution, and application time.
    pub fn transition(&mut self, next: ProposalState, current_grant: u64) -> Result<(), HitlError> {
        use ProposalState::*;
        match (&self.state, &next) {
            (
                Open,
                Decided {
                    decision_id,
                    grant_version,
                    winner,
                    actor,
                },
            ) => {
                if *grant_version != current_grant {
                    return Err(HitlError::GrantVersionMismatch);
                }
                if decision_id.is_empty()
                    || actor.is_empty()
                    || !matches!(winner.as_str(), "approve" | "reject" | "revoke")
                {
                    return Err(HitlError::InvalidDecision);
                }
                self.decision_id = Some(decision_id.clone());
                self.approved_grant_version = (winner == "approve").then_some(*grant_version);
            }
            (
                Decided {
                    winner,
                    grant_version,
                    ..
                },
                Executing { attempt_id },
            ) if winner == "approve" => {
                if *grant_version != current_grant {
                    return Err(HitlError::GrantVersionMismatch);
                }
                if attempt_id.0.trim().is_empty() {
                    return Err(HitlError::InvalidDecision);
                }
            }
            (Executing { .. }, Applied { receipt_hash }) => {
                if self.approved_grant_version != Some(current_grant) {
                    return Err(HitlError::GrantVersionMismatch);
                }
                if receipt_hash.trim().is_empty() {
                    return Err(HitlError::InvalidDecision);
                }
            }
            (Decided { winner, .. }, Rejected) if winner != "approve" => {}
            (Open, Expired | Superseded) => {}
            _ => return Err(HitlError::UnexpectedEventForPhase),
        }
        self.state = next;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ProposalState::*;

    #[test]
    fn grants_and_receipts() -> Result<(), HitlError> {
        let mut p = Proposal::default();
        p.transition(
            Decided {
                decision_id: "d".into(),
                winner: "approve".into(),
                actor: "user".into(),
                grant_version: 3,
            },
            3,
        )?;
        let execute = Executing {
            attempt_id: AttemptId("attempt".into()),
        };
        assert_eq!(
            p.transition(execute.clone(), 4),
            Err(HitlError::GrantVersionMismatch)
        );
        assert_eq!(
            p.transition(
                Executing {
                    attempt_id: AttemptId("".into()),
                },
                3,
            ),
            Err(HitlError::InvalidDecision)
        );
        p.transition(execute, 3)?;
        assert_eq!(
            p.transition(
                Applied {
                    receipt_hash: "hash".into(),
                },
                4,
            ),
            Err(HitlError::GrantVersionMismatch)
        );
        assert_eq!(
            p.transition(
                Applied {
                    receipt_hash: "".into(),
                },
                3,
            ),
            Err(HitlError::InvalidDecision)
        );
        let applied = Applied {
            receipt_hash: "hash".into(),
        };
        p.transition(applied.clone(), 3)?;
        assert_eq!(p.query("d"), Some(&applied));
        assert_eq!(p.query("other"), None);
        Ok(())
    }
}

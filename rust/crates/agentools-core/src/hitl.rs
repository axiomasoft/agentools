//! Human decisions. Keep the decision ID across execution for receipt queries.
use crate::ids::AttemptId;
use serde::{Deserialize, Serialize};

/// Durable proposal status.
#[allow(missing_docs)]
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum ProposalState {
    Open,
    Decided {
        decision_id: String,
        winner: String,
        actor: String,
        grant_version: u64,
    },
    Executing {
        attempt_id: AttemptId,
    },
    Applied {
        receipt_hash: String,
    },
    Rejected,
    Expired,
    Superseded,
}
/// One proposal and its O7 lookup key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Proposal {
    state: ProposalState,
    decision_id: Option<String>,
}
impl Default for Proposal {
    fn default() -> Self {
        Self {
            state: ProposalState::Open,
            decision_id: None,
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
    /// Validate authorization at both decision and application time.
    pub fn transition(
        &mut self,
        next: ProposalState,
        current_grant: u64,
    ) -> Result<(), &'static str> {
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
                    return Err("grant_version_mismatch");
                }
                if decision_id.is_empty()
                    || actor.is_empty()
                    || !matches!(winner.as_str(), "approve" | "reject" | "revoke")
                {
                    return Err("invalid_decision");
                }
                self.decision_id = Some(decision_id.clone());
            }
            (
                Decided {
                    winner,
                    grant_version,
                    ..
                },
                Executing { .. },
            ) if winner == "approve" => {
                if *grant_version != current_grant {
                    return Err("grant_version_mismatch");
                }
            }
            (Decided { winner, .. }, Rejected) if winner != "approve" => {}
            (Open, Expired | Superseded) | (Executing { .. }, Applied { .. }) => {}
            _ => return Err("unexpected_event_for_phase"),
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
    fn grants_and_receipts() -> Result<(), &'static str> {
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
            Err("grant_version_mismatch")
        );
        p.transition(execute, 3)?;
        let applied = Applied {
            receipt_hash: "hash".into(),
        };
        p.transition(applied.clone(), 3)?;
        assert_eq!(p.query("d"), Some(&applied));
        assert_eq!(p.query("other"), None);
        Ok(())
    }
}

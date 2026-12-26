//! Attempt recovery and retry fencing logic.
use super::error::{DecisionError, DecisionErrorCode::*};
use super::types::{
    AttemptKind, AttemptState, AttemptState::*, Decision, IdempotencyClass, Intent, PolicySnapshot,
    RunPhase::*, RunState, SuspendReason,
};
use crate::ids::derive_attempt_id;

/// Optional recovery inputs. A receipt lookup must be explicitly supported by the owner.
#[derive(Debug, Default, Clone, Copy)]
pub struct Recovery {
    /// Physical attempt number in the current step.
    pub attempt_no: u32,
    /// Owner implements lookup by decision ID.
    pub queryable: bool,
    /// Current authorization version when applying an approval.
    pub grant_version: Option<u64>,
}

pub(crate) fn recover(
    s: &mut RunState,
    cause: String,
    p: &PolicySnapshot,
    r: Recovery,
    out: &mut Vec<Intent>,
) -> Result<(), DecisionError> {
    let Some(Fenced {
        attempt_id,
        kind,
        idem_class,
        idem_key,
        ..
    }) = s.active_attempt.clone()
    else {
        return Err(s.error(ActiveAttemptConflict));
    };
    s.active_attempt = Some(Unknown {
        attempt_id: attempt_id.clone(),
        cause,
    });
    match idem_class {
        IdempotencyClass::ReadOnly => {
            if kind == AttemptKind::Model && p.requires_budget {
                s.budget_reserved = false;
                out.push(Intent::ReserveBudget);
            } else {
                let next = r
                    .attempt_no
                    .checked_add(1)
                    .ok_or_else(|| s.error(ActiveAttemptConflict))?;
                out.push(Intent::Dispatch {
                    attempt_id: derive_attempt_id(&s.turn_id, s.running()?, next),
                });
            }
        }
        IdempotencyClass::Keyed if !idem_key.is_empty() => {
            out.push(Intent::Dispatch { attempt_id });
        }
        _ if r.queryable => out.push(Intent::Query { attempt_id }),
        _ => s.phase = Suspended(SuspendReason::Reconciliation { attempt_id }),
    }
    Ok(())
}

/// Commit this replacement before sending a recovery dispatch.
pub fn fence_retry(
    state: &RunState,
    original: &AttemptState,
    policy: &PolicySnapshot,
    attempt_no: u32,
) -> Result<Decision, DecisionError> {
    let conflict = || state.error(ActiveAttemptConflict);
    let Some(Unknown {
        attempt_id: lost, ..
    }) = &state.active_attempt
    else {
        return Err(conflict());
    };
    let Fenced {
        attempt_id,
        epoch,
        kind,
        idem_class,
        idem_key,
        request_hash,
    } = original
    else {
        return Err(conflict());
    };
    if lost != attempt_id
        || *epoch > state.epoch
        || request_hash.is_empty()
        || !matches!(state.phase, Running { .. } | Publishing)
        || state.policy_hash != policy.policy_hash
    {
        return Err(conflict());
    }
    let mut intents = Vec::new();
    let (id, key) = match idem_class {
        IdempotencyClass::Keyed if !idem_key.is_empty() => (attempt_id.clone(), idem_key.clone()),
        IdempotencyClass::ReadOnly => {
            let next = attempt_no.checked_add(1).ok_or_else(conflict)?;
            let id = derive_attempt_id(&state.turn_id, state.running()?, next);
            if *kind == AttemptKind::Model && policy.requires_budget {
                if !state.budget_reserved {
                    return Err(state.error(BudgetNotReserved));
                }
                intents.push(Intent::Dispatch {
                    attempt_id: id.clone(),
                });
            }
            (id.clone(), id.0)
        }
        _ => return Err(conflict()),
    };
    let mut next_state = state.clone();
    next_state.version = state.version.checked_add(1).ok_or_else(conflict)?;
    next_state.active_attempt = Some(Fenced {
        attempt_id: id,
        epoch: state.epoch,
        kind: *kind,
        idem_class: *idem_class,
        idem_key: key,
        request_hash: request_hash.clone(),
    });
    Ok(Decision {
        expected_version: state.version,
        next_state,
        intents,
        policy_hash: policy.policy_hash.clone(),
    })
}

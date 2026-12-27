//! Pure turn state transition functions.
use super::error::{DecisionError, DecisionErrorCode::*};
use super::recovery::{Recovery, recover};
use super::types::{
    AttemptKind, AttemptOutcome, AttemptState::*, Decision, IdempotencyClass, Intent,
    PolicySnapshot, ReconcileOutcome, RunEvent, RunEvent::*, RunPhase::*, RunState, SuspendReason,
    TerminalOutcome,
};
use crate::ids::{derive_attempt_id, derive_delivery_id};

/// Decide with conservative defaults when the owner has no lookup capability.
pub fn decide(
    state: &RunState,
    event: &RunEvent,
    policy: &PolicySnapshot,
    now_ms: i64,
) -> Result<Decision, DecisionError> {
    decide_with_recovery(state, event, policy, now_ms, Recovery::default())
}

/// Decide with explicit owner capabilities and attempt counter from the journal.
pub fn decide_with_recovery(
    state: &RunState,
    event: &RunEvent,
    policy: &PolicySnapshot,
    now_ms: i64,
    recovery: Recovery,
) -> Result<Decision, DecisionError> {
    let err = |code| state.error(code);
    let unexpected = || err(UnexpectedEventForPhase);
    match event {
        LeaseAcquired { epoch } if *epoch <= state.epoch => return Err(err(StaleEpoch)),
        EffectSettled { epoch, .. } | EffectOutcomeUnknown { epoch, .. }
            if *epoch != state.epoch =>
        {
            return Err(err(StaleEpoch));
        }
        _ => {}
    }
    if matches!(state.phase, Terminal(_)) {
        return Err(err(TerminalStateImmutable));
    }
    if !state.policy_hash.is_empty() && state.policy_hash != policy.policy_hash {
        return Err(unexpected());
    }
    let mut s = state.clone();
    s.version = s.version.checked_add(1).ok_or_else(unexpected)?;
    s.policy_hash.clone_from(&policy.policy_hash);
    let mut intents = vec![];
    match event {
        TurnAdmitted {
            history_cursor,
            policy_hash,
            ..
        } if s.phase == Queued && policy_hash == &policy.policy_hash => {
            s.history_cursor = *history_cursor;
            s.phase = Running { step: 0 };
        }
        LeaseAcquired { epoch } => {
            s.epoch = *epoch;
            if matches!(s.active_attempt, Some(Fenced { epoch: old, .. }) if old < *epoch) {
                recover(&mut s, "LeaseLost".into(), policy, recovery, &mut intents)?;
            }
        }
        ContextCompiled { context_hash } => {
            let step = s.running()?;
            s.idle()?;
            if step >= policy.max_steps {
                return Err(unexpected());
            }
            s.guards_passed.clear();
            if policy.requires_budget && !s.budget_reserved {
                intents.push(Intent::ReserveBudget);
            } else {
                let attempt_id = derive_attempt_id(&s.turn_id, step, 0);
                s.active_attempt = Some(Fenced {
                    attempt_id: attempt_id.clone(),
                    epoch: s.epoch,
                    kind: AttemptKind::Model,
                    idem_class: IdempotencyClass::ReadOnly,
                    idem_key: attempt_id.0.clone(),
                    request_hash: context_hash.clone(),
                });
                intents.push(Intent::Dispatch { attempt_id });
            }
        }
        BudgetReserved { .. } => {
            if s.phase == Suspended(SuspendReason::Budget) {
                s.phase = Running { step: 0 };
            }
            s.running()?;
            s.budget_reserved = true;
        }
        BudgetDenied { code } => {
            s.running()?;
            s.idle()?;
            s.budget_reserved = false;
            s.phase = Suspended(SuspendReason::Budget);
            intents.push(Intent::EmitStatus { code: code.clone() });
        }
        EffectSettled {
            attempt_id, epoch, ..
        }
        | EffectOutcomeUnknown {
            attempt_id, epoch, ..
        } => {
            if !matches!(&s.active_attempt, Some(Fenced { attempt_id: id, epoch: e, .. }) if id == attempt_id && e == epoch)
            {
                return Err(err(ActiveAttemptConflict));
            }
            if let EffectOutcomeUnknown { cause, .. } = event {
                recover(&mut s, cause.clone(), policy, recovery, &mut intents)?;
            } else if let EffectSettled { outcome, .. } = event {
                s.active_attempt = Some(Settled {
                    attempt_id: attempt_id.clone(),
                    outcome: outcome.clone(),
                });
                match outcome {
                    AttemptOutcome::Succeeded { receipt_hash } if s.phase == Publishing => {
                        s.phase = Terminal(TerminalOutcome::Completed {
                            delivery_id: derive_delivery_id(&s.turn_id),
                            result_hash: receipt_hash.clone(),
                        });
                    }
                    AttemptOutcome::Failed { code, .. } => {
                        s.phase = Terminal(TerminalOutcome::Failed { code: code.clone() });
                    }
                    _ => {
                        s.phase = Running {
                            step: s.running()?.checked_add(1).ok_or_else(unexpected)?,
                        };
                        s.guards_passed.clear();
                        if policy.required_guards.is_empty() {
                            s.publish(policy, &mut intents)?;
                        }
                    }
                }
            }
        }
        QueryResolved {
            attempt_id,
            outcome,
        } => {
            if !matches!(&s.active_attempt, Some(Unknown { attempt_id: id, .. }) if id == attempt_id)
            {
                return Err(err(ActiveAttemptConflict));
            }
            s.active_attempt = Some(Reconciled {
                attempt_id: attempt_id.clone(),
                outcome: outcome.clone(),
            });
            if s.phase == Publishing {
                s.phase = match outcome {
                    ReconcileOutcome::Found { receipt_hash } => {
                        Terminal(TerminalOutcome::Completed {
                            delivery_id: derive_delivery_id(&s.turn_id),
                            result_hash: receipt_hash.clone(),
                        })
                    }
                    ReconcileOutcome::NotFound => Suspended(SuspendReason::Reconciliation {
                        attempt_id: attempt_id.clone(),
                    }),
                };
            } else if matches!(s.phase, Suspended(SuspendReason::Reconciliation { .. })) {
                s.phase = Running { step: 0 };
            }
        }
        GuardEvaluated { guard, passed, .. } => {
            s.running()?;
            s.idle()?;
            if !policy.required_guards.contains(guard) {
                return Err(err(RequiredGuardMissing));
            }
            if *passed {
                if !s.guards_passed.contains(guard) {
                    s.guards_passed.push(guard.clone());
                }
                s.publish(policy, &mut intents)?;
            } else {
                s.guards_passed.retain(|g| g != guard);
            }
        }
        ApprovalDecided {
            proposal_id,
            grant_version,
            decision,
            ..
        } if matches!(&s.phase, Suspended(SuspendReason::Approval { proposal_id: id }) if id == proposal_id) =>
        {
            if recovery.grant_version != Some(*grant_version) {
                return Err(err(GrantVersionMismatch));
            }
            s.phase = match decision.as_str() {
                "approve" => Running { step: 0 },
                "reject" | "revoke" => Terminal(TerminalOutcome::Cancelled {
                    reason: decision.clone(),
                }),
                _ => return Err(unexpected()),
            };
        }
        CancelRequested { reason } => {
            s.idle()?;
            s.phase = Terminal(TerminalOutcome::Cancelled {
                reason: reason.clone(),
            });
        }
        Tick { now_ms: at } if *at > now_ms => intents.push(Intent::ScheduleWake { at_ms: *at }),
        Tick { .. } => {}
        _ => return Err(unexpected()),
    }
    Ok(Decision {
        expected_version: state.version,
        next_state: s,
        intents,
        policy_hash: policy.policy_hash.clone(),
    })
}

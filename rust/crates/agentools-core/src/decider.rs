//! Pure run decisions. An outbound intent is executed only after committing its fence.
use crate::ids::*;
use AttemptState::*;
use DecisionErrorCode::*;
use RunEvent::*;
use RunPhase::*;
use serde::{Deserialize, Serialize};

/// Target of a physical request.
#[allow(missing_docs)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AttemptKind {
    Model,
    Tool,
    Publish,
}

/// Permitted recovery strategy.
#[allow(missing_docs)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum IdempotencyClass {
    ReadOnly,
    Keyed,
    NonIdempotent,
}

/// Definitive response from the owner.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum AttemptOutcome {
    Succeeded { receipt_hash: String },
    Failed { code: String, retryable: bool },
}

/// Result of a receipt lookup.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ReconcileOutcome {
    Found { receipt_hash: String },
    NotFound,
}

/// Durable state of the current attempt.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum AttemptState {
    Fenced {
        attempt_id: AttemptId,
        epoch: u64,
        kind: AttemptKind,
        idem_class: IdempotencyClass,
        idem_key: String,
        request_hash: String,
    },
    Settled {
        attempt_id: AttemptId,
        outcome: AttemptOutcome,
    },
    /// Uncertainty is an external-world state, NEVER a bool on DecisionError!
    Unknown {
        attempt_id: AttemptId,
        cause: String,
    },
    Reconciled {
        attempt_id: AttemptId,
        outcome: ReconcileOutcome,
    },
}

/// Prerequisite blocking further execution.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "reason", rename_all = "snake_case")]
pub enum SuspendReason {
    Approval { proposal_id: ProposalId },
    Budget,
    Reconciliation { attempt_id: AttemptId },
}

/// Absorbing turn outcome.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "snake_case")]
pub enum TerminalOutcome {
    Completed {
        delivery_id: DeliveryId,
        result_hash: String,
    },
    Failed {
        code: String,
    },
    Cancelled {
        reason: String,
    },
}

/// Current position in the turn.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "phase", rename_all = "snake_case")]
pub enum RunPhase {
    Queued,
    Running { step: u32 },
    Suspended(SuspendReason),
    Publishing,
    Terminal(TerminalOutcome),
}

/// Versioned projection of the turn.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunState {
    pub turn_id: TurnId,
    pub phase: RunPhase,
    pub version: u64,
    pub epoch: u64,
    pub policy_hash: String,
    pub history_cursor: u64,
    pub budget_reserved: bool,
    pub active_attempt: Option<AttemptState>,
    pub guards_passed: Vec<String>,
}

/// Observation supplied by the host.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum RunEvent {
    TurnAdmitted {
        turn_key: String,
        history_cursor: u64,
        policy_hash: String,
    },
    LeaseAcquired {
        epoch: u64,
    },
    ContextCompiled {
        context_hash: String,
    },
    BudgetReserved {
        reservation_ref: String,
    },
    BudgetDenied {
        code: String,
    },
    EffectSettled {
        attempt_id: AttemptId,
        epoch: u64,
        outcome: AttemptOutcome,
    },
    EffectOutcomeUnknown {
        attempt_id: AttemptId,
        epoch: u64,
        cause: String,
    },
    QueryResolved {
        attempt_id: AttemptId,
        outcome: ReconcileOutcome,
    },
    GuardEvaluated {
        guard: String,
        passed: bool,
        reason: Option<String>,
    },
    ApprovalDecided {
        proposal_id: ProposalId,
        decision_id: String,
        decision: String,
        actor: String,
        grant_version: u64,
    },
    CancelRequested {
        reason: String,
    },
    Tick {
        now_ms: i64,
    },
}

/// Instruction to execute after committing the decision.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "intent", rename_all = "snake_case")]
pub enum Intent {
    Dispatch {
        attempt_id: AttemptId,
    },
    Query {
        attempt_id: AttemptId,
    },
    ReserveBudget,
    RequestApproval {
        proposal_id: ProposalId,
    },
    Publish {
        delivery_id: DeliveryId,
        content_ref: String,
    },
    ScheduleWake {
        at_ms: i64,
    },
    EmitStatus {
        code: String,
    },
}

/// Immutable inputs to policy checks.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PolicySnapshot {
    pub policy_hash: String,
    pub required_guards: Vec<String>,
    pub max_steps: u32,
    pub requires_budget: bool,
}

/// Conditional state replacement and its outbox.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Decision {
    pub expected_version: u64,
    pub next_state: RunState,
    pub intents: Vec<Intent>,
    pub policy_hash: String,
}

/// Deterministic refusal without any side effect.
#[allow(missing_docs)]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionError {
    pub code: DecisionErrorCode,
    pub phase: &'static str,
}

/// Stable rejection categories.
#[allow(missing_docs)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecisionErrorCode {
    TerminalStateImmutable,
    StaleEpoch,
    UnexpectedEventForPhase,
    ActiveAttemptConflict,
    BudgetNotReserved,
    RequiredGuardMissing,
    GrantVersionMismatch,
}

impl RunState {
    fn error(&self, code: DecisionErrorCode) -> DecisionError {
        let phase = match self.phase {
            Queued => "queued",
            Running { .. } => "running",
            Suspended(_) => "suspended",
            Publishing => "publishing",
            Terminal(_) => "terminal",
        };
        DecisionError { code, phase }
    }
    fn running(&self) -> Result<u32, DecisionError> {
        if let Running { step } = self.phase {
            Ok(step)
        } else {
            Err(self.error(UnexpectedEventForPhase))
        }
    }
    fn idle(&self) -> Result<(), DecisionError> {
        if matches!(self.active_attempt, Some(Fenced { .. } | Unknown { .. })) {
            return Err(self.error(ActiveAttemptConflict));
        }
        Ok(())
    }
    fn publish(
        &mut self,
        policy: &PolicySnapshot,
        out: &mut Vec<Intent>,
    ) -> Result<(), DecisionError> {
        if !policy
            .required_guards
            .iter()
            .all(|g| self.guards_passed.contains(g))
        {
            return Ok(());
        }
        let step = self.running()?;
        self.idle()?;
        if policy.requires_budget && !self.budget_reserved {
            return Err(self.error(BudgetNotReserved));
        }
        let delivery_id = derive_delivery_id(&self.turn_id);
        let content_ref = match &self.active_attempt {
            Some(
                Settled {
                    outcome: AttemptOutcome::Succeeded { receipt_hash },
                    ..
                }
                | Reconciled {
                    outcome: ReconcileOutcome::Found { receipt_hash },
                    ..
                },
            ) => receipt_hash.clone(),
            None => self.turn_id.0.clone(),
            _ => return Err(self.error(UnexpectedEventForPhase)),
        };
        self.phase = Publishing;
        self.active_attempt = Some(Fenced {
            attempt_id: derive_attempt_id(&self.turn_id, step, 0),
            epoch: self.epoch,
            kind: AttemptKind::Publish,
            idem_class: IdempotencyClass::Keyed,
            idem_key: delivery_id.0.clone(),
            request_hash: crate::hash::digest(&content_ref),
        });
        out.push(Intent::Publish {
            delivery_id,
            content_ref,
        });
        Ok(())
    }
}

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

fn recover(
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
                out.push(Intent::ReserveBudget)
            } else {
                let next = r
                    .attempt_no
                    .checked_add(1)
                    .ok_or_else(|| s.error(ActiveAttemptConflict))?;
                out.push(Intent::Dispatch {
                    attempt_id: derive_attempt_id(&s.turn_id, s.running()?, next),
                })
            }
        }
        // The attempt ID addresses the immutable original request and idempotency key.
        IdempotencyClass::Keyed if !idem_key.is_empty() => {
            out.push(Intent::Dispatch { attempt_id })
        }
        _ if r.queryable => out.push(Intent::Query { attempt_id }),
        _ => s.phase = Suspended(SuspendReason::Reconciliation { attempt_id }),
    }
    Ok(())
}

/// Commit this replacement before sending a recovery dispatch. The caller
/// supplies the immutable original fence from the journal, never a new body.
/// The dispatch already exists in the outbox unless budget admission delayed it.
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
            if matches!(s.active_attempt,Some(Fenced{epoch:old,..}) if old<*epoch) {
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
                intents.push(Intent::Dispatch { attempt_id })
            }
        }
        BudgetReserved { .. } => {
            if s.phase == Suspended(SuspendReason::Budget) {
                s.phase = Running { step: 0 }
            }
            s.running()?;
            s.budget_reserved = true;
        }
        BudgetDenied { code } => {
            s.running()?;
            s.idle()?;
            s.budget_reserved = false;
            s.phase = Suspended(SuspendReason::Budget);
            intents.push(Intent::EmitStatus { code: code.clone() })
        }
        EffectSettled {
            attempt_id, epoch, ..
        }
        | EffectOutcomeUnknown {
            attempt_id, epoch, ..
        } => {
            if !matches!(&s.active_attempt,Some(Fenced{attempt_id:id,epoch:e,..}) if id==attempt_id&&e==epoch)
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
                        })
                    }
                    AttemptOutcome::Failed { code, .. } => {
                        s.phase = Terminal(TerminalOutcome::Failed { code: code.clone() })
                    }
                    _ => {
                        s.phase = Running {
                            step: s.running()?.checked_add(1).ok_or_else(unexpected)?,
                        };
                        s.guards_passed.clear();
                        if policy.required_guards.is_empty() {
                            s.publish(policy, &mut intents)?
                        }
                    }
                }
            }
        }
        QueryResolved {
            attempt_id,
            outcome,
        } => {
            if !matches!(&s.active_attempt,Some(Unknown{attempt_id:id,..}) if id==attempt_id) {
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
                s.phase = Running { step: 0 }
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
                    s.guards_passed.push(guard.clone())
                }
                s.publish(policy, &mut intents)?;
            } else {
                s.guards_passed.retain(|g| g != guard)
            }
        }
        ApprovalDecided {
            proposal_id,
            grant_version,
            decision,
            ..
        } if matches!(&s.phase,Suspended(SuspendReason::Approval{proposal_id:id}) if id==proposal_id) =>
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
            }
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jcs;
    fn setup() -> (RunState, PolicySnapshot) {
        (
            RunState {
                turn_id: TurnId("turn".into()),
                phase: Running { step: 1 },
                version: 3,
                epoch: 1,
                policy_hash: "p".into(),
                history_cursor: 0,
                budget_reserved: false,
                active_attempt: None,
                guards_passed: vec![],
            },
            PolicySnapshot {
                policy_hash: "p".into(),
                required_guards: vec!["policy".into(), "billing".into()],
                max_steps: 4,
                requires_budget: false,
            },
        )
    }

    #[test]
    fn lease_loss_matrix() -> Result<(), DecisionError> {
        use IdempotencyClass::*;
        let (mut s, p) = setup();
        for class in [ReadOnly, Keyed, NonIdempotent] {
            let id = AttemptId("old".into());
            s.active_attempt = Some(Fenced {
                attempt_id: id.clone(),
                epoch: 1,
                kind: AttemptKind::Tool,
                idem_class: class,
                idem_key: "key".into(),
                request_hash: "hash".into(),
            });
            let event = LeaseAcquired { epoch: 2 };
            let d = decide(&s, &event, &p, 0)?;
            assert_eq!(
                d.next_state.active_attempt,
                Some(Unknown {
                    attempt_id: id.clone(),
                    cause: "LeaseLost".into()
                })
            );
            assert_eq!(
                decide(&d.next_state, &LeaseAcquired { epoch: 1 }, &p, 0),
                Err(d.next_state.error(StaleEpoch))
            );
            match class {
                ReadOnly => assert_eq!(
                    d.intents,
                    vec![Intent::Dispatch {
                        attempt_id: AttemptId("att_7c501a2d5b7c41dee2efd25a29".into())
                    }]
                ),
                Keyed => assert_eq!(d.intents, vec![Intent::Dispatch { attempt_id: id }]),
                NonIdempotent => {
                    assert!(d.intents.is_empty());
                    assert_eq!(
                        d.next_state.phase,
                        Suspended(SuspendReason::Reconciliation {
                            attempt_id: id.clone()
                        })
                    );
                    assert_eq!(
                        decide_with_recovery(
                            &s,
                            &event,
                            &p,
                            0,
                            Recovery {
                                queryable: true,
                                ..Recovery::default()
                            }
                        )?
                        .intents,
                        vec![Intent::Query { attempt_id: id }]
                    )
                }
            }
        }
        Ok(())
    }

    #[test]
    fn paid_recovery_requires_new_budget() -> Result<(), DecisionError> {
        let (mut s, mut p) = setup();
        p.requires_budget = true;
        s.budget_reserved = true;
        let old = decide(
            &s,
            &ContextCompiled {
                context_hash: "body".into(),
            },
            &p,
            0,
        )?
        .next_state;
        let original = old
            .active_attempt
            .as_ref()
            .ok_or_else(|| s.error(ActiveAttemptConflict))?;
        let lost = decide(&old, &LeaseAcquired { epoch: 2 }, &p, 0)?;
        assert_eq!(lost.intents, vec![Intent::ReserveBudget]);
        assert_eq!(
            fence_retry(&lost.next_state, original, &p, 0),
            Err(s.error(BudgetNotReserved))
        );
        let paid = decide(
            &lost.next_state,
            &BudgetReserved {
                reservation_ref: "r".into(),
            },
            &p,
            0,
        )?;
        let retry = fence_retry(&paid.next_state, original, &p, 0)?;
        let id = derive_attempt_id(&s.turn_id, 1, 1);
        assert_eq!(
            retry.intents,
            vec![Intent::Dispatch {
                attempt_id: id.clone()
            }]
        );
        assert!(
            matches!(&retry.next_state.active_attempt,Some(Fenced{epoch:2,request_hash,..}) if request_hash=="body")
        );
        let settled = EffectSettled {
            attempt_id: id,
            epoch: 2,
            outcome: AttemptOutcome::Succeeded {
                receipt_hash: "result".into(),
            },
        };
        assert!(decide(&retry.next_state, &settled, &p, 0).is_ok());
        Ok(())
    }

    #[test]
    fn guards_and_replay() -> Result<(), DecisionError> {
        let (s, p) = setup();
        let guard = |name: &str| GuardEvaluated {
            guard: name.into(),
            passed: true,
            reason: None,
        };
        let first = decide(&s, &guard("policy"), &p, 0)?;
        assert!(first.intents.is_empty());
        assert_eq!(first, decide(&s, &guard("policy"), &p, 0)?);
        assert_eq!(jcs::canonicalize(&serde_json::json!(first.next_state)),Ok(r#"{"active_attempt":null,"budget_reserved":false,"epoch":1,"guards_passed":["policy"],"history_cursor":0,"phase":{"phase":"running","step":1},"policy_hash":"p","turn_id":"turn","version":4}"#.into()));
        let last = decide(&first.next_state, &guard("billing"), &p, 0)?;
        assert_eq!(
            last.intents,
            vec![Intent::Publish {
                delivery_id: DeliveryId("dlv_ee582a50016dbafb64393fd70a".into()),
                content_ref: "turn".into()
            }]
        );
        assert!(decide(&last.next_state, &guard("billing"), &p, 0).is_err());
        Ok(())
    }
}

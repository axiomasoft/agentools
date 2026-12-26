//! Pure data model for the turn decider state machine.
use super::error::{DecisionError, DecisionErrorCode};
use crate::ids::*;
use serde::{Deserialize, Serialize};

/// Target of a physical request.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AttemptKind {
    /// LLM inference request.
    Model,
    /// Business tool execution.
    Tool,
    /// Outbound final reply publication.
    Publish,
}

/// Permitted recovery strategy for an attempt.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum IdempotencyClass {
    /// Safe to retry with a fresh attempt ID.
    ReadOnly,
    /// Safe to retry using the immutable original idempotency key.
    Keyed,
    /// Must reconcile or suspend instead of blindly retrying.
    NonIdempotent,
}

/// Definitive response from the effect owner.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum AttemptOutcome {
    /// Effect completed with a durable receipt digest.
    Succeeded {
        /// Hash of the committed receipt.
        receipt_hash: String,
    },
    /// Effect failed definitively.
    Failed {
        /// Stable failure code.
        code: String,
        /// Whether the caller may retry under policy.
        retryable: bool,
    },
}

/// Result of a receipt lookup during reconciliation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ReconcileOutcome {
    /// Owner confirmed the effect committed.
    Found {
        /// Hash of the recovered receipt.
        receipt_hash: String,
    },
    /// Owner confirmed no effect was committed.
    NotFound,
}

/// Durable state of the current attempt.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum AttemptState {
    /// Intent durably fenced before outbound dispatch.
    Fenced {
        /// Unique attempt identifier.
        attempt_id: AttemptId,
        /// Lease fencing epoch at dispatch time.
        epoch: u64,
        /// Kind of physical request.
        kind: AttemptKind,
        /// Recovery classification.
        idem_class: IdempotencyClass,
        /// Idempotency key bound to the attempt.
        idem_key: String,
        /// Canonical hash of the outbound request payload.
        request_hash: String,
    },
    /// Attempt reached a definitive outcome.
    Settled {
        /// Unique attempt identifier.
        attempt_id: AttemptId,
        /// Definitive outcome reported by the owner.
        outcome: AttemptOutcome,
    },
    /// Uncertainty is an external-world state, never a bool on [`DecisionError`].
    Unknown {
        /// Unique attempt identifier.
        attempt_id: AttemptId,
        /// Diagnostic cause (e.g. `LeaseLost`).
        cause: String,
    },
    /// Previously unknown attempt resolved via reconciliation query.
    Reconciled {
        /// Unique attempt identifier.
        attempt_id: AttemptId,
        /// Outcome returned by the owner lookup.
        outcome: ReconcileOutcome,
    },
}

/// Prerequisite blocking further execution.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "reason", rename_all = "snake_case")]
pub enum SuspendReason {
    /// Waiting on human approval decision.
    Approval {
        /// Pending confirmation proposal ID.
        proposal_id: ProposalId,
    },
    /// Waiting on budget reservation.
    Budget,
    /// Waiting on manual or asynchronous receipt reconciliation.
    Reconciliation {
        /// Unknown attempt requiring reconciliation.
        attempt_id: AttemptId,
    },
}

/// Absorbing turn outcome.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "snake_case")]
pub enum TerminalOutcome {
    /// Turn completed and published a delivery.
    Completed {
        /// Published delivery identifier.
        delivery_id: DeliveryId,
        /// Hash of the published result.
        result_hash: String,
    },
    /// Turn terminated with failure.
    Failed {
        /// Stable failure code.
        code: String,
    },
    /// Turn cancelled before completion.
    Cancelled {
        /// Cancellation reason.
        reason: String,
    },
}

/// Current position in the turn lifecycle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "phase", rename_all = "snake_case")]
pub enum RunPhase {
    /// Admitted to queue, awaiting execution start.
    Queued,
    /// Actively executing a turn step.
    Running {
        /// Zero-based step index.
        step: u32,
    },
    /// Paused awaiting an external prerequisite.
    Suspended(SuspendReason),
    /// Publishing the final delivery.
    Publishing,
    /// Absorbing terminal state.
    Terminal(TerminalOutcome),
}

/// Versioned projection of the turn state.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunState {
    /// Stable turn identifier.
    pub turn_id: TurnId,
    /// Current lifecycle phase.
    pub phase: RunPhase,
    /// Monotonic optimistic-concurrency version.
    pub version: u64,
    /// Current lease fencing epoch.
    pub epoch: u64,
    /// Pinned policy snapshot hash.
    pub policy_hash: String,
    /// History stream cursor bound at turn admission.
    pub history_cursor: u64,
    /// Whether budget has been reserved for the next paid step.
    pub budget_reserved: bool,
    /// Current fenced/settled/unknown/reconciled attempt, if any.
    pub active_attempt: Option<AttemptState>,
    /// Required guards already satisfied for the current step.
    pub guards_passed: Vec<String>,
}

/// Observation supplied by the host runtime.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum RunEvent {
    /// Turn admitted into the runtime queue.
    TurnAdmitted {
        /// Turn idempotency key.
        turn_key: String,
        /// Snapshot history cursor.
        history_cursor: u64,
        /// Pinned policy hash.
        policy_hash: String,
    },
    /// Worker acquired a strictly newer lease epoch.
    LeaseAcquired {
        /// New fencing epoch.
        epoch: u64,
    },
    /// Prompt/context compiled for the current step.
    ContextCompiled {
        /// Digest of compiled context.
        context_hash: String,
    },
    /// Budget reservation confirmed.
    BudgetReserved {
        /// Reservation handle.
        reservation_ref: String,
    },
    /// Budget reservation denied.
    BudgetDenied {
        /// Denial code.
        code: String,
    },
    /// Outbound effect settled definitively.
    EffectSettled {
        /// Attempt identifier.
        attempt_id: AttemptId,
        /// Epoch of the settled attempt.
        epoch: u64,
        /// Definitive outcome.
        outcome: AttemptOutcome,
    },
    /// Outbound effect outcome became unknown (e.g. transport drop).
    EffectOutcomeUnknown {
        /// Attempt identifier.
        attempt_id: AttemptId,
        /// Epoch of the unknown attempt.
        epoch: u64,
        /// Cause string.
        cause: String,
    },
    /// Receipt lookup completed for an unknown attempt.
    QueryResolved {
        /// Attempt identifier.
        attempt_id: AttemptId,
        /// Lookup outcome.
        outcome: ReconcileOutcome,
    },
    /// Policy or safety guard finished evaluating.
    GuardEvaluated {
        /// Guard name.
        guard: String,
        /// Whether the guard passed.
        passed: bool,
        /// Optional diagnostic reason.
        reason: Option<String>,
    },
    /// Human approval decision arrived.
    ApprovalDecided {
        /// Proposal identifier.
        proposal_id: ProposalId,
        /// Decision identifier.
        decision_id: String,
        /// Decision wire string (`approve`, `reject`, `revoke`).
        decision: String,
        /// Acting principal.
        actor: String,
        /// Authorization grant version.
        grant_version: u64,
    },
    /// Cancellation requested by caller or operator.
    CancelRequested {
        /// Cancellation reason.
        reason: String,
    },
    /// Scheduler timer tick.
    Tick {
        /// Current timestamp in milliseconds.
        now_ms: i64,
    },
}

/// Outbox instruction to execute after committing the decision.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "intent", rename_all = "snake_case")]
pub enum Intent {
    /// Dispatch a fenced attempt.
    Dispatch {
        /// Attempt identifier to dispatch.
        attempt_id: AttemptId,
    },
    /// Query the owner for an unknown attempt's receipt.
    Query {
        /// Attempt identifier to query.
        attempt_id: AttemptId,
    },
    /// Reserve budget before the next paid step.
    ReserveBudget,
    /// Request human approval for a proposal.
    RequestApproval {
        /// Proposal identifier.
        proposal_id: ProposalId,
    },
    /// Publish final reply delivery.
    Publish {
        /// Deterministic delivery identifier.
        delivery_id: DeliveryId,
        /// Reference to published content/receipt.
        content_ref: String,
    },
    /// Schedule a wake-up tick.
    ScheduleWake {
        /// Target wake time in milliseconds.
        at_ms: i64,
    },
    /// Emit a status notification.
    EmitStatus {
        /// Status code.
        code: String,
    },
}

/// Immutable inputs to policy checks.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PolicySnapshot {
    /// Digest of the policy snapshot.
    pub policy_hash: String,
    /// Guards that must pass prior to publication.
    pub required_guards: Vec<String>,
    /// Maximum allowed step index.
    pub max_steps: u32,
    /// True when model steps require prior budget reservation.
    pub requires_budget: bool,
}

/// Conditional state replacement and its outbox intents.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Decision {
    /// Expected prior [`RunState::version`].
    pub expected_version: u64,
    /// Resulting state to persist atomically.
    pub next_state: RunState,
    /// Outbox intents to execute post-commit.
    pub intents: Vec<Intent>,
    /// Policy hash under which the decision was computed.
    pub policy_hash: String,
}

impl RunState {
    pub(crate) fn error(&self, code: DecisionErrorCode) -> DecisionError {
        let phase = match self.phase {
            RunPhase::Queued => "queued",
            RunPhase::Running { .. } => "running",
            RunPhase::Suspended(_) => "suspended",
            RunPhase::Publishing => "publishing",
            RunPhase::Terminal(_) => "terminal",
        };
        DecisionError { code, phase }
    }

    pub(crate) fn running(&self) -> Result<u32, DecisionError> {
        if let RunPhase::Running { step } = self.phase {
            Ok(step)
        } else {
            Err(self.error(DecisionErrorCode::UnexpectedEventForPhase))
        }
    }

    pub(crate) fn idle(&self) -> Result<(), DecisionError> {
        if matches!(
            self.active_attempt,
            Some(AttemptState::Fenced { .. } | AttemptState::Unknown { .. })
        ) {
            return Err(self.error(DecisionErrorCode::ActiveAttemptConflict));
        }
        Ok(())
    }

    pub(crate) fn publish(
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
            return Err(self.error(DecisionErrorCode::BudgetNotReserved));
        }
        let delivery_id = derive_delivery_id(&self.turn_id);
        let content_ref = match &self.active_attempt {
            Some(
                AttemptState::Settled {
                    outcome: AttemptOutcome::Succeeded { receipt_hash },
                    ..
                }
                | AttemptState::Reconciled {
                    outcome: ReconcileOutcome::Found { receipt_hash },
                    ..
                },
            ) => receipt_hash.clone(),
            None => self.turn_id.0.clone(),
            _ => return Err(self.error(DecisionErrorCode::UnexpectedEventForPhase)),
        };
        self.phase = RunPhase::Publishing;
        self.active_attempt = Some(AttemptState::Fenced {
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

//! Action journal, revision v1. ALC-16 fixes the order of refusals.
use crate::{
    hash::{ct_eq, digest},
    jcs,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use thiserror::Error;

/// The closed ALC-11 state set.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionStatus {
    /// Action created, not yet started.
    Created,
    /// Action actively executing.
    Running,
    /// Waiting for human confirmation decision.
    AwaitingConfirmation,
    /// Executing an external effect.
    Applying,
    /// Task binding lost with an effect in flight; reconciliation required.
    ReconciliationRequired,
    /// Terminal successful outcome.
    Completed,
    /// Terminal human rejection/revocation.
    Rejected,
    /// Terminal confirmation expiration.
    Expired,
    /// Terminal failure outcome.
    Failed,
    /// Terminal cancelled outcome.
    Cancelled,
}
use ActionStatus::*;

/// ALC-5 envelope. Retaining the raw kind makes unknown events hashable.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EventEnvelope {
    /// Unique event identifier within the action stream.
    pub event_id: String,
    /// Action stream identifier.
    pub action_id: String,
    /// Strictly sequential 1-based sequence number.
    pub seq: u64,
    /// Optimistic concurrency sequence precondition.
    pub expected_prev_seq: u64,
    /// Non-empty RFC 3339 event timestamp.
    pub ts: String,
    /// Actor descriptor (`type` and `id`).
    pub actor: Value,
    /// Event kind wire name.
    pub kind: String,
    /// Event schema version (>= 1).
    pub event_version: u32,
    /// Specification revision (`v1`).
    pub spec_rev: String,
    /// Event payload object.
    pub payload: Value,
    /// Optional monotonic fencing epoch.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub epoch: Option<u64>,
    /// Optional chain hash pointer to the previous event.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prev_hash: Option<String>,
}

/// Typed journal failures in guard order.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum FoldError {
    /// Event appended after a terminal status.
    #[error("terminal_action")]
    Terminal,
    /// Non-contiguous sequence number.
    #[error("sequence_gap")]
    Sequence,
    /// `expected_prev_seq` does not match stream head.
    #[error("version_conflict")]
    Conflict,
    /// Missing, zero, or stale fencing epoch.
    #[error("stale_epoch")]
    Epoch,
    /// Hash-chain pointer mismatch.
    #[error("chain_broken")]
    Chain,
    /// Malformed envelope or duplicate `event_id`.
    #[error("invalid_envelope")]
    Envelope,
    /// Event violates the lifecycle transition table.
    #[error("transition_not_in_table")]
    Transition,
}
use FoldError::*;

impl EventEnvelope {
    /// ALC-36 excludes the chain pointer from the digest.
    pub fn record_hash(&self) -> Result<String, FoldError> {
        let mut v = serde_json::to_value(self).map_err(|_| Envelope)?;
        v.as_object_mut().ok_or(Envelope)?.remove("prev_hash");
        Ok(digest(jcs::canonicalize(&v).map_err(|_| Envelope)?))
    }
}

/// Projection reconstructed exclusively from journal entries.
#[derive(Default, Debug, PartialEq, Eq)]
pub struct State {
    /// Current lifecycle status (`None` before `action_created`).
    pub status: Option<ActionStatus>,
    /// Latest committed sequence number.
    pub seq: u64,
    /// Latest fencing epoch.
    pub epoch: u64,
    /// Hash of the latest committed event.
    pub prev_hash: Option<String>,
    /// Recorded input values keyed by name.
    pub inputs: BTreeMap<String, Value>,
    /// Tracked effect states keyed by `effect_id`.
    pub effects: BTreeMap<String, String>,
    /// True once cancellation has been requested.
    pub cancellation_requested: bool,
    /// Active confirmation proposal identifier.
    pub proposal_id: Option<String>,
    /// True when the active confirmation proposal was approved.
    pub approved: bool,
}

impl State {
    fn apply(&mut self, e: &EventEnvelope) -> Result<(), FoldError> {
        let payload = &e.payload;
        let field = |key: &str| {
            payload
                .get(key)
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .ok_or(Transition)
        };
        let pending = self.effects.values().any(|k| k == "effect_requested");
        let target = match (self.status, e.kind.as_str()) {
            (None, "action_created") if e.seq == 1 => Created, // T1
            (Some(st @ (Created | Running)), "input_recorded") => {
                // T2,5
                self.inputs.insert(
                    field("name")?.into(),
                    payload.get("value").ok_or(Transition)?.clone(),
                );
                st
            }
            (Some(st), "epoch_started") => {
                // T3,6,16,21,29
                self.epoch = payload
                    .get("epoch")
                    .and_then(Value::as_u64)
                    .or(e.epoch)
                    .ok_or(Epoch)?;
                st
            }
            (Some(Created), "action_started") => Running, // T4
            (Some(st @ (Running | AwaitingConfirmation)), "confirmation_requested") => {
                // T7,15
                let id = field("proposal_id")?;
                let has_deadline_ms = payload.get("deadline_ms").is_some_and(Value::is_u64);
                if field("deadline").is_err() && !has_deadline_ms {
                    return Err(Transition);
                }
                if st == AwaitingConfirmation
                    && (self.proposal_id.as_deref() == Some(id)
                        || payload.get("supersedes").and_then(Value::as_str)
                            != self.proposal_id.as_deref())
                {
                    return Err(Transition);
                }
                self.proposal_id = Some(id.into());
                self.approved = false;
                AwaitingConfirmation
            }
            (Some(Running | Applying), "effect_requested") => {
                // T8,20
                let id = field("effect_id")?;
                let gate_required =
                    payload.get("gate_required").and_then(Value::as_bool) == Some(true);
                if self.effects.get(id).is_some_and(|k| k != "effect_failed")
                    || (gate_required && !self.approved)
                {
                    return Err(Transition);
                }
                self.effects.insert(id.into(), e.kind.clone());
                self.approved = false;
                Applying
            }
            (Some(Running), "action_completed") if !pending => Completed, // T9
            (
                Some(Running | AwaitingConfirmation | Applying | ReconciliationRequired),
                "action_failed",
            ) => Failed, // T10,17,22,30
            (Some(AwaitingConfirmation), "confirmation_resolved") => {
                // T11..14
                let pid = field("proposal_id")?;
                if Some(pid) != self.proposal_id.as_deref() {
                    return Err(Transition);
                }
                match field("decision")? {
                    "approve" => {
                        self.approved = true;
                        Running
                    }
                    "reject" | "revoke" => Rejected,
                    "expire" => Expired,
                    _ => return Err(Transition),
                }
            }
            (Some(Applying | ReconciliationRequired), "effect_confirmed" | "effect_failed") => {
                // T18,19,27,28
                let id = field("effect_id")?;
                if self.effects.get(id).map(String::as_str) != Some("effect_requested") {
                    return Err(Transition);
                }
                self.effects.insert(id.into(), e.kind.clone());
                Running
            }
            (Some(st @ (Running | Applying)), "task_bound") => st, // T23,24
            (Some(Running), "task_binding_lost") if !pending => Running, // T25
            (Some(Applying), "task_binding_lost") if pending => ReconciliationRequired, // T26
            (Some(st), "cancellation_requested") => {
                self.cancellation_requested = true;
                st
            } // T31..35
            (Some(st @ (Created | Running | AwaitingConfirmation)), "action_cancelled")
                if self.cancellation_requested && (st != Running || !pending) =>
            {
                Cancelled
            } // T36..38
            (
                _,
                "action_created"
                | "action_started"
                | "input_recorded"
                | "epoch_started"
                | "confirmation_requested"
                | "confirmation_resolved"
                | "effect_requested"
                | "effect_confirmed"
                | "effect_failed"
                | "action_completed"
                | "action_failed"
                | "task_bound"
                | "task_binding_lost"
                | "cancellation_requested"
                | "action_cancelled",
            ) => return Err(Transition),
            _ => return Ok(()), // ALC-15: ignore unknown future kinds even before action_created.
        };
        self.status = Some(target);
        Ok(())
    }
}

/// Fold one action in sequence order. Require the complete ALC-35 chain when enabled.
pub fn fold(events: &[EventEnvelope], chain_enabled: bool) -> Result<State, FoldError> {
    let mut s = State::default();
    let mut seen_ids = BTreeSet::new();
    for e in events {
        if matches!(
            s.status,
            Some(Completed | Rejected | Expired | Failed | Cancelled)
        ) {
            return Err(Terminal);
        }
        if e.seq != s.seq + 1 {
            return Err(Sequence);
        }
        if e.expected_prev_seq != s.seq {
            return Err(Conflict);
        }
        match e.kind.as_str() {
            "effect_requested" | "effect_confirmed" | "effect_failed"
                if s.epoch == 0 || e.epoch != Some(s.epoch) =>
            {
                return Err(Epoch);
            }
            "epoch_started" => {
                let next = e
                    .payload
                    .get("epoch")
                    .and_then(Value::as_u64)
                    .or(e.epoch)
                    .ok_or(Epoch)?;
                if next <= s.epoch || e.epoch.is_some_and(|x| x != next) {
                    return Err(Epoch);
                }
            }
            _ => {}
        }
        if chain_enabled {
            let matches = match (&e.prev_hash, &s.prev_hash) {
                (None, None) => true,
                (Some(a), Some(b)) => ct_eq(a.as_bytes(), b.as_bytes()),
                _ => false,
            };
            if !matches {
                return Err(Chain);
            }
        }
        if e.spec_rev != "v1"
            || e.event_version == 0
            || e.event_id.is_empty()
            || e.action_id.is_empty()
            || e.ts.trim().is_empty()
            || !seen_ids.insert(e.event_id.as_str())
            || events
                .first()
                .is_none_or(|first| first.action_id != e.action_id)
            || !e.payload.is_object()
            || !matches!(
                e.actor.get("type").and_then(Value::as_str),
                Some("user" | "agent" | "system")
            )
            || e.actor
                .get("id")
                .and_then(Value::as_str)
                .is_none_or(str::is_empty)
        {
            return Err(Envelope);
        }
        s.apply(e)?;
        s.seq = e.seq;
        s.prev_hash = Some(e.record_hash()?);
    }
    Ok(s)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn journal(rows: &[(&str, Value)]) -> Result<Vec<EventEnvelope>, FoldError> {
        let mut events = vec![];
        let mut prev_hash = None;
        for (i, (kind, payload)) in rows.iter().enumerate() {
            let event = EventEnvelope {
                action_id: "a".into(),
                event_id: i.to_string(),
                seq: i as u64 + 1,
                expected_prev_seq: i as u64,
                ts: "2000-01-01T00:00:00Z".into(),
                actor: json!({"type":"system","id":"worker"}),
                kind: (*kind).into(),
                payload: payload.clone(),
                event_version: 1,
                spec_rev: "v1".into(),
                epoch: kind.starts_with("effect_").then_some(1),
                prev_hash,
            };
            prev_hash = Some(event.record_hash()?);
            events.push(event);
        }
        Ok(events)
    }

    #[test]
    fn replay_and_guard_precedence() -> Result<(), FoldError> {
        let mut events = journal(&[
            ("action_created", json!({})),
            ("action_started", json!({})),
            ("epoch_started", json!({"epoch":1})),
            ("future_kind", json!({"v":1})),
            ("effect_requested", json!({"effect_id":"one"})),
            ("task_binding_lost", json!({})),
            ("effect_confirmed", json!({"effect_id":"one"})),
            ("action_completed", json!({})),
        ])?;
        assert_eq!(
            fold(events.get(..6).ok_or(Envelope)?, true)?.status,
            Some(ReconciliationRequired)
        );
        assert_eq!(fold(&events, true)?.status, Some(Completed));
        if let Some(first) = events.first().cloned() {
            events.push(first);
        }
        assert_eq!(fold(&events, true), Err(Terminal));
        if let Some(ev) = events.get_mut(3) {
            ev.payload = json!({"v":2});
        }
        assert_eq!(fold(&events, true), Err(Chain));
        if let Some(ev) = events.get_mut(4) {
            ev.epoch = Some(0);
        }
        assert_eq!(fold(&events, true), Err(Epoch));
        if let Some(ev) = events.get_mut(4) {
            ev.expected_prev_seq = 0;
        }
        assert_eq!(fold(&events, true), Err(Conflict));
        if let Some(ev) = events.get_mut(4) {
            ev.seq = 99;
        }
        assert_eq!(fold(&events, true), Err(Sequence));
        Ok(())
    }

    #[test]
    fn confirmation_cancellation_and_hardening_guards() -> Result<(), FoldError> {
        for (decision, status) in [
            ("approve", Running),
            ("reject", Rejected),
            ("revoke", Rejected),
            ("expire", Expired),
        ] {
            let events = journal(&[
                ("action_created", json!({})),
                ("action_started", json!({})),
                (
                    "confirmation_requested",
                    json!({"proposal_id":"p","deadline_ms":1}),
                ),
                (
                    "confirmation_requested",
                    json!({"proposal_id":"q","deadline_ms":2,"supersedes":"p"}),
                ),
                (
                    "confirmation_resolved",
                    json!({"proposal_id":"q","decision":decision}),
                ),
            ])?;
            assert_eq!(fold(&events, true)?.status, Some(status));
        }

        // Missing proposal_id on confirmation_resolved must fail.
        let missing_pid = journal(&[
            ("action_created", json!({})),
            ("action_started", json!({})),
            (
                "confirmation_requested",
                json!({"proposal_id":"p","deadline_ms":1}),
            ),
            ("confirmation_resolved", json!({"decision":"approve"})),
        ])?;
        assert_eq!(fold(&missing_pid, true), Err(Transition));

        // Known core lifecycle event before action_created must fail.
        let started_first = journal(&[("action_started", json!({}))])?;
        assert_eq!(fold(&started_first, true), Err(Transition));

        // ALC-15: unknown extension event before action_created is retained without transition.
        let unknown_first = journal(&[("vendor.unknown", json!({"opaque": "preserve"}))])?;
        let unknown_state = fold(&unknown_first, false)?;
        assert_eq!(unknown_state.status, None);
        assert_eq!(unknown_state.seq, 1);

        // Empty ts must fail.
        let mut empty_ts = journal(&[("action_created", json!({}))])?;
        if let Some(ev) = empty_ts.get_mut(0) {
            ev.ts = " ".into();
        }
        assert_eq!(fold(&empty_ts, false), Err(Envelope));

        // Duplicate event_id must fail.
        let mut dup = journal(&[("action_created", json!({})), ("action_started", json!({}))])?;
        if let Some(ev) = dup.get_mut(1) {
            ev.event_id = "0".into();
        }
        assert_eq!(fold(&dup, false), Err(Envelope));

        // Effect before epoch_started (epoch == 0) must fail.
        let mut no_epoch = journal(&[
            ("action_created", json!({})),
            ("action_started", json!({})),
            ("effect_requested", json!({"effect_id":"e1"})),
        ])?;
        if let Some(ev) = no_epoch.get_mut(2) {
            ev.epoch = Some(0);
        }
        assert_eq!(fold(&no_epoch, false), Err(Epoch));

        let mut events = journal(&[
            ("action_created", json!({})),
            ("cancellation_requested", json!({})),
            ("action_cancelled", json!({})),
        ])?;
        assert_eq!(fold(&events, true)?.status, Some(Cancelled));
        if let Some(ev) = events.get_mut(1) {
            ev.kind = "action_cancelled".into();
        }
        assert_eq!(fold(&events, true), Err(Transition));
        Ok(())
    }
}

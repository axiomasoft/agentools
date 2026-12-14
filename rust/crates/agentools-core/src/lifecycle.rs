//! Action journal, revision v1. ALC-16 fixes the order of refusals.
use crate::{hash::digest, jcs};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use thiserror::Error;

/// The closed ALC-11 state set.
#[allow(missing_docs)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionStatus {
    Created,
    Running,
    AwaitingConfirmation,
    Applying,
    ReconciliationRequired,
    Completed,
    Rejected,
    Expired,
    Failed,
    Cancelled,
}
use ActionStatus::*;
/// ALC-5 envelope. Retaining the raw kind makes unknown events hashable.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EventEnvelope {
    pub event_id: String,
    pub action_id: String,
    pub seq: u64,
    pub expected_prev_seq: u64,
    pub ts: String,
    pub actor: Value,
    pub kind: String,
    pub event_version: u32,
    pub spec_rev: String,
    pub payload: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub epoch: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prev_hash: Option<String>,
}
/// Typed journal failures in guard order.
#[allow(missing_docs)]
#[derive(Debug, Error, PartialEq, Eq)]
pub enum FoldError {
    #[error("terminal_action")]
    Terminal,
    #[error("sequence_gap")]
    Sequence,
    #[error("version_conflict")]
    Conflict,
    #[error("stale_epoch")]
    Epoch,
    #[error("chain_broken")]
    Chain,
    #[error("invalid_envelope")]
    Envelope,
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
#[allow(missing_docs)]
#[derive(Default, Debug, PartialEq, Eq)]
pub struct State {
    pub status: Option<ActionStatus>,
    pub seq: u64,
    pub epoch: u64,
    pub prev_hash: Option<String>,
    pub inputs: BTreeMap<String, Value>,
    pub effects: BTreeMap<String, String>,
    pub cancellation_requested: bool,
    pub proposal_id: Option<String>,
    pub approved: bool,
}

impl State {
    fn apply(&mut self, e: &EventEnvelope) -> Result<(), FoldError> {
        let payload = &e.payload;
        let field = |key: &str| {
            payload[key]
                .as_str()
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
                self.epoch = payload["epoch"].as_u64().or(e.epoch).ok_or(Epoch)?;
                st
            }
            (Some(Created), "action_started") => Running, // T4
            (Some(st @ (Running | AwaitingConfirmation)), "confirmation_requested") => {
                // T7,15
                let id = field("proposal_id")?;
                if field("deadline").is_err() && !payload["deadline_ms"].is_u64() {
                    return Err(Transition);
                }
                if st == AwaitingConfirmation
                    && (self.proposal_id.as_deref() == Some(id)
                        || payload["supersedes"].as_str() != self.proposal_id.as_deref())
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
                if self.effects.get(id).is_some_and(|k| k != "effect_failed")
                    || (payload["gate_required"] == true && !self.approved)
                {
                    return Err(Transition);
                }
                self.effects.insert(id.into(), e.kind.clone());
                self.approved = false;
                Applying
            }
            (Some(Running), "action_completed") => Completed, // T9
            (
                Some(Running | AwaitingConfirmation | Applying | ReconciliationRequired),
                "action_failed",
            ) => Failed, // T10,17,22,30
            (Some(AwaitingConfirmation), "confirmation_resolved") => {
                // T11..14
                if payload["proposal_id"]
                    .as_str()
                    .is_some_and(|id| Some(id) != self.proposal_id.as_deref())
                {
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
            _ => return Ok(()), // ALC-15
        };
        self.status = Some(target);
        Ok(())
    }
}

/// Fold one action in sequence order. Require the complete ALC-35 chain when enabled.
pub fn fold(events: &[EventEnvelope], chain_enabled: bool) -> Result<State, FoldError> {
    let mut s = State::default();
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
                if e.epoch != Some(s.epoch) =>
            {
                return Err(Epoch);
            }
            "epoch_started" => {
                let next = e.payload["epoch"].as_u64().or(e.epoch).ok_or(Epoch)?;
                if next <= s.epoch || e.epoch.is_some_and(|x| x != next) {
                    return Err(Epoch);
                }
            }
            _ => {}
        }
        if chain_enabled && e.prev_hash != s.prev_hash {
            return Err(Chain);
        }
        if e.spec_rev != "v1"
            || e.event_version == 0
            || e.event_id.is_empty()
            || e.action_id.is_empty()
            || events
                .first()
                .is_none_or(|first| first.action_id != e.action_id)
            || !e.payload.is_object()
            || !matches!(e.actor["type"].as_str(), Some("user" | "agent" | "system"))
            || e.actor["id"].as_str().is_none_or(str::is_empty)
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
            fold(&events[..6], true)?.status,
            Some(ReconciliationRequired)
        );
        assert_eq!(fold(&events, true)?.status, Some(Completed));
        events.push(events[0].clone());
        assert_eq!(fold(&events, true), Err(Terminal));
        events[3].payload = json!({"v":2});
        assert_eq!(fold(&events, true), Err(Chain));
        events[4].epoch = Some(0);
        assert_eq!(fold(&events, true), Err(Epoch));
        events[4].expected_prev_seq = 0;
        assert_eq!(fold(&events, true), Err(Conflict));
        events[4].seq = 99;
        assert_eq!(fold(&events, true), Err(Sequence));
        Ok(())
    }

    #[test]
    fn confirmation_and_cancellation_guards() -> Result<(), FoldError> {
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
        let mut events = journal(&[
            ("action_created", json!({})),
            ("cancellation_requested", json!({})),
            ("action_cancelled", json!({})),
        ])?;
        assert_eq!(fold(&events, true)?.status, Some(Cancelled));
        events[1].kind = "action_cancelled".into();
        assert_eq!(fold(&events, true), Err(Transition));
        Ok(())
    }
}

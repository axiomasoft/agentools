//! Ordered event replay state machine with strict sequence-gap detection.
use serde_json::Value;
use std::collections::BTreeMap;
use thiserror::Error;

/// Replay validation failures.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ReplayError {
    /// Expected a snapshot response payload.
    #[error("expected snapshot response")]
    ExpectedSnapshot,
    /// Snapshot sequence did not strictly advance the current cursor.
    #[error("snapshot_seq ({snapshot_seq}) must advance cursor ({cursor_seq})")]
    StaleSnapshot {
        /// Sequence reported by the snapshot.
        snapshot_seq: u64,
        /// Current cursor sequence.
        cursor_seq: u64,
    },
    /// Required snapshot/event field was missing or malformed.
    #[error("missing or invalid replay field: {0}")]
    InvalidField(&'static str),
    /// Non-contiguous event sequence encountered (`seq != cursor + 1`).
    #[error("sequence gap: expected {expected}, got {actual}")]
    SequenceGap {
        /// Next expected contiguous sequence number.
        expected: u64,
        /// Observed sequence number.
        actual: u64,
    },
}

/// Tracks snapshot installation, deduplication, tombstones, and contiguous replay.
#[derive(Debug, Default)]
pub struct EventReplayState {
    /// Last applied sequence cursor.
    pub cursor_seq: u64,
    /// Snapshot sequence installed, if any.
    pub snapshot_seq: Option<u64>,
    /// Active interactive commands keyed by `command_id`.
    pub active_commands: BTreeMap<String, Value>,
    /// Terminal/revoked command tombstones keyed by `command_id`.
    pub tombstones: BTreeMap<String, Value>,
    /// Buffered event sequences dropped as already covered by cursor.
    pub dropped_buffered_seqs: Vec<u64>,
    /// Event sequences newly applied in order.
    pub applied_seqs: Vec<u64>,
    /// Replayed event sequences deduplicated because `seq <= cursor_seq`.
    pub deduplicated_seqs: Vec<u64>,
}

impl EventReplayState {
    /// Create replay state starting from `initial_cursor_seq`.
    pub fn new(initial_cursor_seq: u64) -> Self {
        Self {
            cursor_seq: initial_cursor_seq,
            ..Self::default()
        }
    }

    /// Install a compacted snapshot and return its tail event sequences.
    pub fn install_snapshot(&mut self, snap: &Value) -> Result<Vec<u64>, ReplayError> {
        if snap.get("kind").and_then(Value::as_str) != Some("snapshot") {
            return Err(ReplayError::ExpectedSnapshot);
        }
        let snapshot_seq = snap
            .get("snapshot_seq")
            .and_then(Value::as_u64)
            .ok_or(ReplayError::InvalidField("snapshot_seq"))?;
        if snapshot_seq <= self.cursor_seq {
            return Err(ReplayError::StaleSnapshot {
                snapshot_seq,
                cursor_seq: self.cursor_seq,
            });
        }
        self.snapshot_seq = Some(snapshot_seq);
        self.cursor_seq = snapshot_seq;

        self.active_commands.clear();
        if let Some(active) = snap.get("active_commands").and_then(Value::as_array) {
            for cmd in active {
                if let Some(id) = cmd.get("command_id").and_then(Value::as_str) {
                    self.active_commands.insert(id.to_owned(), cmd.clone());
                }
            }
        }

        self.tombstones.clear();
        let tombstones = snap
            .get("tombstones")
            .and_then(Value::as_array)
            .ok_or(ReplayError::InvalidField("tombstones"))?;
        for t in tombstones {
            if let Some(id) = t.get("command_id").and_then(Value::as_str) {
                self.tombstones.insert(id.to_owned(), t.clone());
            }
        }

        let mut tail_seqs = Vec::new();
        let events = snap
            .get("events")
            .and_then(Value::as_array)
            .ok_or(ReplayError::InvalidField("events"))?;
        for ev in events {
            let seq = ev
                .get("seq")
                .and_then(Value::as_u64)
                .ok_or(ReplayError::InvalidField("seq"))?;
            tail_seqs.push(seq);
        }
        Ok(tail_seqs)
    }

    /// Consume buffered events, dropping already-applied ones and rejecting gaps.
    pub fn consume_buffered(&mut self, buffered_events: &[Value]) -> Result<(), ReplayError> {
        for ev in buffered_events {
            let seq = ev
                .get("seq")
                .and_then(Value::as_u64)
                .ok_or(ReplayError::InvalidField("seq"))?;
            if seq <= self.cursor_seq {
                self.dropped_buffered_seqs.push(seq);
            } else if seq == self.cursor_seq.saturating_add(1) {
                self.cursor_seq = seq;
                self.applied_seqs.push(seq);
            } else {
                return Err(ReplayError::SequenceGap {
                    expected: self.cursor_seq.saturating_add(1),
                    actual: seq,
                });
            }
        }
        Ok(())
    }

    /// Consume replayed events, deduplicating covered ones and rejecting gaps.
    pub fn consume_replayed(&mut self, events: &[Value]) -> Result<(), ReplayError> {
        for ev in events {
            let seq = ev
                .get("seq")
                .and_then(Value::as_u64)
                .ok_or(ReplayError::InvalidField("seq"))?;
            if seq <= self.cursor_seq {
                self.deduplicated_seqs.push(seq);
            } else if seq == self.cursor_seq.saturating_add(1) {
                self.cursor_seq = seq;
                self.applied_seqs.push(seq);
            } else {
                return Err(ReplayError::SequenceGap {
                    expected: self.cursor_seq.saturating_add(1),
                    actual: seq,
                });
            }
        }
        Ok(())
    }

    /// Check whether `command_id` has a tombstone at `revoked_at_seq`.
    pub fn has_tombstone(&self, command_id: &str, revoked_at_seq: u64) -> bool {
        self.tombstones.get(command_id).is_some_and(|t| {
            t.get("revoked_at_seq").and_then(Value::as_u64) == Some(revoked_at_seq)
        })
    }

    /// Return the normalized closure reason for a tombstoned command.
    pub fn tombstone_closure_reason(&self, command_id: &str) -> Option<&str> {
        self.tombstones
            .get(command_id)
            .and_then(|t| t.get("closure_reason"))
            .and_then(Value::as_str)
    }

    /// Return the sorted active command IDs.
    pub fn active_command_ids(&self) -> Vec<String> {
        self.active_commands.keys().cloned().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn detects_sequence_gaps_and_deduplicates() -> Result<(), ReplayError> {
        let mut state = EventReplayState::new(10);
        state.consume_replayed(&[json!({"seq": 10}), json!({"seq": 11})])?;
        assert_eq!(state.deduplicated_seqs, vec![10]);
        assert_eq!(state.applied_seqs, vec![11]);
        assert_eq!(
            state.consume_replayed(&[json!({"seq": 13})]),
            Err(ReplayError::SequenceGap {
                expected: 12,
                actual: 13
            })
        );
        Ok(())
    }
}

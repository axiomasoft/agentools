use std::path::Path;

use rusqlite::{Connection, OptionalExtension, Transaction, params};

use crate::{Error, Result, conn};

/// Encapsulated durable SQLite store for conversations, turns, and attempts.
pub struct SqliteBotStore {
    db: Connection,
}

impl SqliteBotStore {
    /// Open (or create with `0600` permissions) a durable SQLite bot store.
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        Ok(Self {
            db: conn::open(path)?,
        })
    }

    /// Atomically validate an existing conversation or create a new one.
    pub fn ensure_conversation(
        &mut self,
        id: &str,
        tenant_id: &str,
        bot_id: &str,
        bot_revision: i64,
        policy_version: &str,
    ) -> Result<()> {
        conn::write(&mut self.db, |tx| {
            let existing: Option<(String, i64)> = tx
                .query_row(
                    "SELECT bot_id, bot_revision FROM agt_conversations WHERE id = ?1",
                    [id],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                )
                .optional()?;
            if let Some((existing_bot, existing_rev)) = existing {
                if existing_bot != bot_id || existing_rev != bot_revision {
                    return Err(Error::Conflict);
                }
                return Ok(());
            }
            tx.execute(
                "INSERT INTO agt_conversations
                 (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, 'active', strftime('%Y-%m-%dT%H:%M:%fZ','now'), strftime('%Y-%m-%dT%H:%M:%fZ','now'))",
                params![id, tenant_id, bot_id, bot_revision, policy_version],
            )?;
            Ok(())
        })
    }

    /// Admit or idempotently replay a user turn.
    pub fn admit_turn(
        &mut self,
        conversation: &str,
        trigger: &str,
        body_ref: &str,
        policy_hash: &str,
        turn_id: &str,
        delivery_id: &str,
    ) -> Result<String> {
        admit_turn_local(
            &mut self.db,
            conversation,
            trigger,
            body_ref,
            policy_hash,
            turn_id,
            delivery_id,
        )
    }

    /// Return the published assistant message body for a completed trigger.
    pub fn inspect_published(&self, conversation: &str, key: &str) -> Result<Option<String>> {
        let body: Option<String> = self
            .db
            .query_row(
                "SELECT m.body_ref FROM agt_turns t
                 JOIN agt_messages m ON m.id = t.published_ref
                 WHERE t.conversation_key = ?1 AND t.trigger_key = ?2 AND t.state = 'completed'",
                [conversation, key],
                |r| r.get(0),
            )
            .optional()?;
        Ok(body)
    }

    /// Compute canonical UTC RFC 3339 `(now, lease_until)` and read the turn cursor.
    pub fn lease_window_and_cursor(
        &self,
        turn_id: &str,
        lease_seconds: u64,
    ) -> Result<(String, String, i64)> {
        let modifier = format!("+{lease_seconds} seconds");
        Ok(self.db.query_row(
            "SELECT strftime('%Y-%m-%dT%H:%M:%fZ', 'now'),
                    strftime('%Y-%m-%dT%H:%M:%fZ', 'now', ?2),
                    history_cursor
             FROM agt_turns WHERE id = ?1",
            params![turn_id, modifier],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )?)
    }

    /// Acquire an exclusive lease on `turn_id`.
    pub fn acquire_lease<'a>(&mut self, id: &'a str, now: &str, until: &str) -> Result<Turn<'a>> {
        acquire_lease(&mut self.db, id, now, until)
    }

    /// Read visible frozen history bounded by the turn's admission cursor.
    pub fn history(&self, turn_id: &str) -> Result<Vec<(i64, String, String)>> {
        history(&self.db, turn_id)
    }

    /// Look up a prior attempt's settled response if succeeded.
    pub fn cached_attempt(&self, attempt_id: &str) -> Result<Option<(String, Option<String>)>> {
        Ok(self
            .db
            .query_row(
                "SELECT state, response_ref FROM agt_attempts WHERE id = ?1",
                [attempt_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?)
    }

    /// Durably fence an outbound attempt before sending bytes.
    pub fn fence_attempt<'a>(&mut self, turn: Turn<'a>, attempt: &Attempt<'_>) -> Result<Turn<'a>> {
        fence_attempt(&mut self.db, turn, attempt)
    }

    /// Atomically settle an attempt, persist optional `usage_json`, and optionally
    /// transition the parent turn to `failed` in the same transaction (P1.2 R1).
    #[allow(clippy::too_many_arguments)]
    pub fn settle_attempt_with_usage<'a>(
        &mut self,
        turn: Turn<'a>,
        attempt_id: &str,
        outcome: &str,
        response_ref: Option<&str>,
        error_code: Option<&str>,
        usage_json: Option<&str>,
        fail_turn: bool,
    ) -> Result<Turn<'a>> {
        settle_attempt_inner(
            &mut self.db,
            turn,
            attempt_id,
            outcome,
            response_ref,
            error_code,
            usage_json,
            fail_turn,
        )
    }

    /// Reclaim an unknown local publish fence when no message was persisted.
    pub fn reclaim_publish_fence(
        &mut self,
        turn: Turn<'_>,
        attempt_id: &str,
        request_hash: &str,
    ) -> Result<bool> {
        conn::write(&mut self.db, |tx| {
            let reclaimed = tx.execute(
                "UPDATE agt_attempts SET state = 'fenced', epoch = ?2
                 WHERE id = ?1 AND state = 'unknown' AND kind = 'publish'
                   AND request_hash = ?3 AND turn_id = ?4
                   AND EXISTS(SELECT 1 FROM agt_turns
                              WHERE id = ?4 AND epoch = ?2 AND version = ?5
                                AND state = 'publishing' AND published_ref IS NULL)",
                params![attempt_id, turn.epoch, request_hash, turn.id, turn.version],
            )?;
            Ok(reclaimed > 0)
        })
    }

    /// Commit an assistant message, its publish attempt, and turn completion atomically.
    pub fn publish_local_atomic<'a>(
        &mut self,
        turn: Turn<'a>,
        attempt_id: &str,
        message_id: &str,
        body_ref: &str,
    ) -> Result<Turn<'a>> {
        publish_local_atomic(&mut self.db, turn, attempt_id, message_id, body_ref)
    }

    /// Append the first verified hash canonicalization profile for a record.
    pub fn pin_hash_verification(&mut self, record_ref: &str, profile: &str) -> Result<()> {
        pin_hash_verification(&mut self.db, record_ref, profile)
    }
}

/// Create an active local conversation with its initial bot revision.
pub fn create_conversation(
    db: &mut Connection,
    id: &str,
    tenant_id: &str,
    bot_id: &str,
    bot_revision: i64,
    policy_version: &str,
) -> Result<()> {
    conn::write(db, |tx| {
        tx.execute(
            "INSERT INTO agt_conversations
             (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, 'active', strftime('%Y-%m-%dT%H:%M:%fZ','now'), strftime('%Y-%m-%dT%H:%M:%fZ','now'))",
            params![id, tenant_id, bot_id, bot_revision, policy_version],
        )?;
        Ok(())
    })
}

fn next_seq(tx: &Transaction<'_>, conversation: &str) -> Result<i64> {
    Ok(tx.query_row(
        "UPDATE agt_conversations SET next_seq = next_seq + 1, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
         WHERE id = ?1 AND status = 'active' RETURNING next_seq - 1",
        [conversation],
        |row| row.get(0),
    )?)
}

/// Admit a user message and freeze its sequence as the inclusive history cursor.
/// Body references must identify immutable content. A replay keeps the original IDs.
pub fn admit_turn_local(
    db: &mut Connection,
    conversation: &str,
    trigger: &str,
    body_ref: &str,
    policy_hash: &str,
    turn_id: &str,
    delivery_id: &str,
) -> Result<String> {
    conn::write(db, |tx| {
        let prior = tx
            .query_row(
                "SELECT t.id, t.policy_hash = ?3 AND m.body_ref = ?4
                 FROM agt_turns t JOIN agt_conversations c
                   ON c.id = t.conversation_key AND c.bot_id = t.bot_id
                 LEFT JOIN agt_messages m
                   ON m.conversation_id = c.id AND m.source_key = t.trigger_key
                  AND m.turn_id = t.id AND m.role = 'user'
                 WHERE c.id = ?1 AND t.trigger_key = ?2",
                params![conversation, trigger, policy_hash, body_ref],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, Option<bool>>(1)?)),
            )
            .optional()?;
        if let Some((id, matches)) = prior {
            return if matches == Some(true) {
                Ok(id)
            } else {
                Err(Error::Conflict)
            };
        }

        let seq = next_seq(tx, conversation)?;
        tx.execute(
            "INSERT INTO agt_turns
             (id, bot_id, bot_revision, conversation_key, trigger_key, ordinal, state,
              canon_profile, policy_hash, history_cursor, delivery_id, created_at, updated_at)
             SELECT ?1, bot_id, bot_revision, id, ?3,
                    (SELECT COALESCE(MAX(ordinal), 0) + 1 FROM agt_turns WHERE conversation_key = ?2),
                    'queued', 'rfc8785-v1', ?4, ?5, ?6,
                    strftime('%Y-%m-%dT%H:%M:%fZ','now'), strftime('%Y-%m-%dT%H:%M:%fZ','now')
             FROM agt_conversations WHERE id = ?2",
            params![turn_id, conversation, trigger, policy_hash, seq, delivery_id],
        )?;
        tx.execute(
            "INSERT INTO agt_messages
             (id, conversation_id, seq, role, body_ref, source_key, turn_id, created_at)
             VALUES (lower(hex(randomblob(16))), ?1, ?2, 'user', ?3, ?4, ?5, strftime('%Y-%m-%dT%H:%M:%fZ','now'))",
            params![conversation, seq, body_ref, trigger, turn_id],
        )?;
        Ok(turn_id.to_owned())
    })
}

/// Visible local context in sequence order, bounded by the stored admission cursor.
pub fn history(db: &Connection, turn_id: &str) -> Result<Vec<(i64, String, String)>> {
    let mut query = db.prepare(
        "SELECT m.seq, m.role, m.body_ref FROM agt_messages m
         JOIN agt_turns t ON m.conversation_id = t.conversation_key
         WHERE t.id = ?1 AND m.seq <= t.history_cursor AND m.visibility = 'visible'
         ORDER BY m.seq",
    )?;
    let rows = query.query_map([turn_id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Optimistic concurrency token. Each successful operation returns its successor.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Turn<'a> {
    /// Admitted turn ID.
    pub id: &'a str,
    /// Expected state version.
    pub version: i64,
    /// Lease generation.
    pub epoch: i64,
}

/// Claim an unleased or expired turn and quarantine unfinished calls by older workers.
/// Turns in `suspended_reconciliation` are excluded from automatic re-leasing (P1.2 R2).
pub fn acquire_lease<'a>(
    db: &mut Connection,
    id: &'a str,
    now: &str,
    until: &str,
) -> Result<Turn<'a>> {
    if until <= now {
        return Err(Error::Conflict);
    }
    conn::write(db, |tx| {
        let turn = tx
            .query_row(
                "UPDATE agt_turns
                 SET epoch = epoch + 1, lease_until = ?2, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
                 WHERE id = ?1 AND (lease_until IS NULL OR lease_until < ?3)
                   AND state NOT IN ('completed', 'failed', 'cancelled', 'suspended_reconciliation')
                 RETURNING version, epoch",
                params![id, until, now],
                |row| {
                    Ok(Turn {
                        id,
                        version: row.get(0)?,
                        epoch: row.get(1)?,
                    })
                },
            )
            .optional()?
            .ok_or(Error::LeaseBusy)?;
        tx.execute(
            "UPDATE agt_attempts SET state = 'unknown'
             WHERE turn_id = ?1 AND state = 'fenced' AND epoch < ?2",
            params![id, turn.epoch],
        )?;
        Ok(turn)
    })
}

fn advance<'a>(tx: &Transaction<'_>, turn: Turn<'a>, state: Option<&str>) -> Result<Turn<'a>> {
    let changed = tx.execute(
        "UPDATE agt_turns SET version = version + 1, state = COALESCE(?4, state),
                 updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
         WHERE id = ?1 AND version = ?2 AND epoch = ?3
           AND ((state IN ('queued', 'running') AND ?4 IN ('running', 'publishing'))
             OR (state IN ('running', 'publishing') AND ?4 IS NULL)
             OR (state IN ('running', 'publishing') AND ?4 = 'failed')
             OR (state = 'publishing' AND ?4 IN ('publishing', 'completed')))",
        params![turn.id, turn.version, turn.epoch, state],
    )?;
    if changed == 0 {
        let (version, epoch): (i64, i64) = tx.query_row(
            "SELECT version, epoch FROM agt_turns WHERE id = ?1",
            [turn.id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        return Err(if epoch != turn.epoch {
            Error::StaleEpoch
        } else if version != turn.version {
            Error::StaleVersion
        } else {
            Error::Conflict
        });
    }
    Ok(Turn {
        version: turn.version + 1,
        ..turn
    })
}

/// Metadata for exactly one physical outbound call.
pub struct Attempt<'a> {
    /// Globally unique attempt ID.
    pub id: &'a str,
    /// Logical step within the turn.
    pub step: i64,
    /// Physical attempt number within the step.
    pub attempt_no: i64,
    /// One of model, tool or publish.
    pub kind: &'a str,
    /// One of read_only, keyed or non_idempotent.
    pub idem_class: &'a str,
    /// For publish, must equal the turn's delivery ID.
    pub idem_key: &'a str,
    /// Digest of the immutable outbound request.
    pub request_hash: &'a str,
}

/// Commit the outbound fence before allowing the caller to send any bytes.
pub fn fence_attempt<'a>(
    db: &mut Connection,
    turn: Turn<'a>,
    attempt: &Attempt<'_>,
) -> Result<Turn<'a>> {
    conn::write(db, |tx| {
        let state = if attempt.kind == "publish" {
            "publishing"
        } else {
            "running"
        };
        let next = advance(tx, turn, Some(state))?;
        let inserted = tx.execute(
            "INSERT INTO agt_attempts
             (id, turn_id, step, attempt_no, kind, idem_class, idem_key, epoch, state, request_hash, fenced_at)
             SELECT ?1, id, ?3, ?4, ?5, ?6, ?7, epoch, 'fenced', ?8, strftime('%Y-%m-%dT%H:%M:%fZ','now')
             FROM agt_turns WHERE id = ?2
               AND (?5 <> 'publish' OR (delivery_id = ?7 AND ?6 = 'keyed'))",
            params![
                attempt.id,
                turn.id,
                attempt.step,
                attempt.attempt_no,
                attempt.kind,
                attempt.idem_class,
                attempt.idem_key,
                attempt.request_hash
            ],
        )?;
        if inserted != 1 {
            return Err(Error::Conflict);
        }
        Ok(next)
    })
}

/// Record a fenced call's outcome. Successful local publications must use
/// [`publish_local_atomic`] so the message and completion cannot diverge.
pub fn settle_attempt<'a>(
    db: &mut Connection,
    turn: Turn<'a>,
    attempt_id: &str,
    outcome: &str,
    response_ref: Option<&str>,
    error_code: Option<&str>,
) -> Result<Turn<'a>> {
    settle_attempt_inner(
        db,
        turn,
        attempt_id,
        outcome,
        response_ref,
        error_code,
        None,
        false,
    )
}

#[allow(clippy::too_many_arguments)]
fn settle_attempt_inner<'a>(
    db: &mut Connection,
    turn: Turn<'a>,
    attempt_id: &str,
    outcome: &str,
    response_ref: Option<&str>,
    error_code: Option<&str>,
    usage_json: Option<&str>,
    fail_turn: bool,
) -> Result<Turn<'a>> {
    if !matches!(outcome, "succeeded" | "failed" | "unknown") {
        return Err(Error::Conflict);
    }
    if fail_turn && outcome != "failed" {
        return Err(Error::Conflict);
    }
    conn::write(db, |tx| {
        let next_state = fail_turn.then_some("failed");
        let next = advance(tx, turn, next_state)?;
        let updated = tx.execute(
            "UPDATE agt_attempts SET state = ?4, response_ref = ?5, error_code = ?6,
                    usage_json = ?7, settled_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
             WHERE id = ?1 AND turn_id = ?2 AND epoch = ?3 AND state = 'fenced'
               AND (kind <> 'publish' OR ?4 <> 'succeeded')",
            params![
                attempt_id,
                turn.id,
                turn.epoch,
                outcome,
                response_ref,
                error_code,
                usage_json
            ],
        )?;
        if updated != 1 {
            return Err(Error::Conflict);
        }
        Ok(next)
    })
}

/// Commit an assistant message, its successful publish attempt and completion together.
pub fn publish_local_atomic<'a>(
    db: &mut Connection,
    turn: Turn<'a>,
    attempt_id: &str,
    message_id: &str,
    body_ref: &str,
) -> Result<Turn<'a>> {
    conn::write(db, |tx| {
        let next = advance(tx, turn, Some("completed"))?;
        let updated = tx.execute(
            "UPDATE agt_attempts SET state = 'succeeded', response_ref = ?4,
                    settled_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
             WHERE id = ?1 AND turn_id = ?2 AND epoch = ?3 AND state = 'fenced'
               AND kind = 'publish' AND idem_key = (SELECT delivery_id FROM agt_turns WHERE id = ?2)",
            params![attempt_id, turn.id, turn.epoch, message_id],
        )?;
        if updated != 1 {
            return Err(Error::Conflict);
        }
        let conversation: String = tx.query_row(
            "UPDATE agt_turns SET published_ref = ?2 WHERE id = ?1 RETURNING conversation_key",
            params![turn.id, message_id],
            |row| row.get(0),
        )?;
        let seq = next_seq(tx, &conversation)?;
        tx.execute(
            "INSERT INTO agt_messages
             (id, conversation_id, seq, role, body_ref, turn_id, created_at)
             VALUES (?1, ?2, ?3, 'assistant', ?4, ?5, strftime('%Y-%m-%dT%H:%M:%fZ','now'))",
            params![message_id, conversation, seq, body_ref, turn.id],
        )?;
        Ok(next)
    })
}

/// Append the first verified profile. An identical replay leaves its timestamp intact.
pub fn pin_hash_verification(db: &mut Connection, record_ref: &str, profile: &str) -> Result<()> {
    conn::write(db, |tx| {
        let inserted = tx.execute(
            "INSERT INTO agt_hash_verifications (record_ref, verified_profile, verified_at)
             VALUES (?1, ?2, strftime('%Y-%m-%dT%H:%M:%fZ','now')) ON CONFLICT(record_ref) DO NOTHING",
            [record_ref, profile],
        )?;
        if inserted == 0 {
            let pinned: String = tx.query_row(
                "SELECT verified_profile FROM agt_hash_verifications WHERE record_ref = ?1",
                [record_ref],
                |row| row.get(0),
            )?;
            if pinned != profile {
                return Err(Error::Conflict);
            }
        }
        Ok(())
    })
}

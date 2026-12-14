use rusqlite::{Connection, OptionalExtension, Transaction, params};

use crate::{Error, Result, conn::write};

/// Create an active local conversation with its initial bot revision.
pub fn create_conversation(
    db: &mut Connection,
    id: &str,
    tenant_id: &str,
    bot_id: &str,
    bot_revision: i64,
    policy_version: &str,
) -> Result<()> {
    write(db, |tx| {
        tx.execute(
            "INSERT INTO agt_conversations
             (id, tenant_id, bot_id, bot_revision, policy_version, status, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)",
            params![id, tenant_id, bot_id, bot_revision, policy_version],
        )?;
        Ok(())
    })
}

fn next_seq(tx: &Transaction<'_>, conversation: &str) -> Result<i64> {
    Ok(tx.query_row(
        "UPDATE agt_conversations SET next_seq = next_seq + 1, updated_at = CURRENT_TIMESTAMP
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
    write(db, |tx| {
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
                    'queued', 'rfc8785-v1', ?4, ?5, ?6, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
             FROM agt_conversations WHERE id = ?2",
            params![turn_id, conversation, trigger, policy_hash, seq, delivery_id],
        )?;
        tx.execute(
            "INSERT INTO agt_messages
             (id, conversation_id, seq, role, body_ref, source_key, turn_id, created_at)
             VALUES (lower(hex(randomblob(16))), ?1, ?2, 'user', ?3, ?4, ?5, CURRENT_TIMESTAMP)",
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
/// Supply both timestamps in the same fixed-width, lexically ordered UTC format.
pub fn acquire_lease<'a>(
    db: &mut Connection,
    id: &'a str,
    now: &str,
    until: &str,
) -> Result<Turn<'a>> {
    if until <= now {
        return Err(Error::Conflict);
    }
    write(db, |tx| {
        let turn = tx.query_row(
            "UPDATE agt_turns SET epoch = epoch + 1, lease_until = ?2, updated_at = CURRENT_TIMESTAMP
             WHERE id = ?1 AND (lease_until IS NULL OR lease_until < ?3)
               AND state NOT IN ('completed', 'failed', 'cancelled')
             RETURNING version, epoch",
            params![id, until, now],
            |row| Ok(Turn { id, version: row.get(0)?, epoch: row.get(1)? }),
        ).optional()?.ok_or(Error::LeaseBusy)?;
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
                 updated_at = CURRENT_TIMESTAMP
         WHERE id = ?1 AND version = ?2 AND epoch = ?3
           AND ((state IN ('queued', 'running') AND ?4 IN ('running', 'publishing'))
             OR (state IN ('running', 'publishing') AND ?4 IS NULL)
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
    write(db, |tx| {
        let state = if attempt.kind == "publish" {
            "publishing"
        } else {
            "running"
        };
        let next = advance(tx, turn, Some(state))?;
        let inserted = tx.execute(
            "INSERT INTO agt_attempts
             (id, turn_id, step, attempt_no, kind, idem_class, idem_key, epoch, state, request_hash, fenced_at)
             SELECT ?1, id, ?3, ?4, ?5, ?6, ?7, epoch, 'fenced', ?8, CURRENT_TIMESTAMP
             FROM agt_turns WHERE id = ?2
               AND (?5 <> 'publish' OR (delivery_id = ?7 AND ?6 = 'keyed'))",
            params![attempt.id, turn.id, attempt.step, attempt.attempt_no, attempt.kind,
                    attempt.idem_class, attempt.idem_key, attempt.request_hash],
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
    if !matches!(outcome, "succeeded" | "failed" | "unknown") {
        return Err(Error::Conflict);
    }
    write(db, |tx| {
        let next = advance(tx, turn, None)?;
        let updated = tx.execute(
            "UPDATE agt_attempts SET state = ?4, response_ref = ?5, error_code = ?6,
                    settled_at = CURRENT_TIMESTAMP
             WHERE id = ?1 AND turn_id = ?2 AND epoch = ?3 AND state = 'fenced'
               AND (kind <> 'publish' OR ?4 <> 'succeeded')",
            params![
                attempt_id,
                turn.id,
                turn.epoch,
                outcome,
                response_ref,
                error_code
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
    write(db, |tx| {
        let next = advance(tx, turn, Some("completed"))?;
        let updated = tx.execute(
            "UPDATE agt_attempts SET state = 'succeeded', response_ref = ?4,
                    settled_at = CURRENT_TIMESTAMP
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
             VALUES (?1, ?2, ?3, 'assistant', ?4, ?5, CURRENT_TIMESTAMP)",
            params![message_id, conversation, seq, body_ref, turn.id],
        )?;
        Ok(next)
    })
}

/// Append the first verified profile. An identical replay leaves its timestamp intact.
pub fn pin_hash_verification(db: &mut Connection, record_ref: &str, profile: &str) -> Result<()> {
    write(db, |tx| {
        let inserted = tx.execute(
            "INSERT INTO agt_hash_verifications (record_ref, verified_profile, verified_at)
             VALUES (?1, ?2, CURRENT_TIMESTAMP) ON CONFLICT(record_ref) DO NOTHING",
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

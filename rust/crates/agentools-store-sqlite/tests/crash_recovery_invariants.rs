//! Exercise durable operations on file-backed, independently opened connections.

use agentools_store_sqlite::{
    Attempt, Error, Turn, acquire_lease, admit_turn_local, conn::open, create_conversation,
    fence_attempt, history, pin_hash_verification, publish_local_atomic, settle_attempt,
};
use rusqlite::{Connection, TransactionBehavior, ffi::SQLITE_CONSTRAINT_UNIQUE};
use tempfile::NamedTempFile;

type TestResult<T = ()> = Result<T, Box<dyn std::error::Error>>;

fn fixture() -> TestResult<(NamedTempFile, Connection)> {
    let file = NamedTempFile::new()?;
    let mut db = open(file.path())?;
    create_conversation(&mut db, "c", "tenant", "bot", 1, "v1")?;
    admit_turn_local(&mut db, "c", "trigger", "original", "policy", "t", "d")?;
    Ok((file, db))
}

fn lease(db: &mut Connection) -> TestResult<Turn<'static>> {
    Ok(acquire_lease(db, "t", "2026-01-01", "2026-01-02")?)
}

fn model() -> Attempt<'static> {
    Attempt {
        id: "m",
        step: 1,
        attempt_no: 1,
        kind: "model",
        idem_class: "read_only",
        idem_key: "k",
        request_hash: "hash",
    }
}

fn publish() -> Attempt<'static> {
    Attempt {
        id: "p",
        step: 2,
        kind: "publish",
        idem_class: "keyed",
        idem_key: "d",
        ..model()
    }
}

fn unique<T, E: Into<Error>>(result: Result<T, E>, columns: &str) -> TestResult {
    let error = result.err().ok_or("expected unique violation")?.into();
    assert!(
        matches!(&error, Error::Sqlite(rusqlite::Error::SqliteFailure(code, _))
        if code.extended_code == SQLITE_CONSTRAINT_UNIQUE),
        "{error}"
    );
    assert!(error.to_string().ends_with(columns), "{error}");
    Ok(())
}

fn text(db: &Connection, sql: &str) -> rusqlite::Result<String> {
    db.query_row(sql, [], |row| row.get(0))
}

#[test]
fn every_connection_is_durable() -> TestResult {
    let (file, db) = fixture()?;
    for connection in [db, open(file.path())?] {
        for (pragma, expected) in [
            ("synchronous", 2),
            ("foreign_keys", 1),
            ("busy_timeout", 5000),
        ] {
            let actual: i64 =
                connection.query_row(&format!("PRAGMA {pragma}"), [], |row| row.get(0))?;
            assert_eq!(actual, expected);
        }
        assert_eq!(text(&connection, "PRAGMA journal_mode")?, "wal");
    }
    Ok(())
}

#[test]
fn admission_replay_conflict_and_frozen_history() -> TestResult {
    let (_file, mut db) = fixture()?;
    for (body, policy) in [("changed", "policy"), ("original", "changed")] {
        assert!(matches!(
            admit_turn_local(&mut db, "c", "trigger", body, policy, "other", "x"),
            Err(Error::Conflict)
        ));
    }
    assert_eq!(
        admit_turn_local(&mut db, "c", "trigger", "original", "policy", "other", "x")?,
        "t"
    );
    assert_eq!(
        text(&db, "SELECT canon_profile FROM agt_turns")?,
        "rfc8785-v1"
    );
    assert_eq!(
        db.query_row("SELECT count(*) FROM agt_turns", [], |row| row
            .get::<_, i64>(0))?,
        1
    );
    let initial = history(&db, "t")?;
    assert_eq!(initial, [(1, "user".into(), "original".into())]);
    unique(
        admit_turn_local(&mut db, "c", "second", "later", "policy", "t2", "d"),
        "agt_turns.delivery_id",
    )?;
    admit_turn_local(&mut db, "c", "second", "later", "policy", "t2", "d2")?;
    assert_eq!(history(&db, "t")?, initial);
    assert_eq!(history(&db, "t2")?.get(1).map(|row| row.0), Some(2));
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute(
        "UPDATE agt_messages SET visibility = 'hidden' WHERE seq = 1",
        [],
    )?;
    tx.commit()?;
    assert_eq!(history(&db, "t2")?, [(2, "user".into(), "later".into())]);
    Ok(())
}

#[test]
fn durable_fence_blocks_duplicates_and_stale_workers() -> TestResult {
    let (file, mut db) = fixture()?;
    let first = lease(&mut db)?;
    let fenced = fence_attempt(&mut db, first, &model())?;
    drop(db);
    let mut db = open(file.path())?;
    assert_eq!(text(&db, "SELECT state FROM agt_attempts")?, "fenced");
    let retry = Attempt {
        id: "retry",
        attempt_no: 2,
        ..model()
    };
    unique(
        fence_attempt(&mut db, fenced, &retry),
        "agt_attempts.turn_id, agt_attempts.step",
    )?;
    assert!(matches!(
        fence_attempt(&mut db, first, &retry),
        Err(Error::StaleVersion)
    ));
    assert!(matches!(
        acquire_lease(&mut db, "t", "2026-01-02", "2026-01-03"),
        Err(Error::LeaseBusy)
    ));
    let current = acquire_lease(&mut db, "t", "2026-01-03", "2026-01-04")?;
    assert_eq!(current.version, fenced.version);
    assert_eq!(current.epoch, fenced.epoch + 1);
    assert_eq!(text(&db, "SELECT state FROM agt_attempts")?, "unknown");
    assert!(matches!(
        settle_attempt(&mut db, fenced, "m", "succeeded", None, None),
        Err(Error::StaleEpoch)
    ));
    assert!(matches!(
        fence_attempt(&mut db, fenced, &publish()),
        Err(Error::StaleEpoch)
    ));
    unique(
        fence_attempt(&mut db, current, &retry),
        "agt_attempts.turn_id, agt_attempts.step",
    )?;
    Ok(())
}

#[test]
fn settlement_and_publication_are_atomic() -> TestResult {
    let (file, mut db) = fixture()?;
    let first = lease(&mut db)?;
    let fenced = fence_attempt(&mut db, first, &model())?;
    assert!(matches!(
        publish_local_atomic(&mut db, fenced, "m", "answer", "reply"),
        Err(Error::Conflict)
    ));
    assert!(matches!(
        settle_attempt(&mut db, fenced, "other", "succeeded", None, None),
        Err(Error::Conflict)
    ));
    let settled = settle_attempt(&mut db, fenced, "m", "succeeded", Some("result"), None)?;
    assert_eq!(settled.version, fenced.version + 1);
    assert_eq!(
        text(&db, "SELECT response_ref FROM agt_attempts")?,
        "result"
    );
    unique(
        fence_attempt(
            &mut db,
            settled,
            &Attempt {
                id: "repeat",
                ..model()
            },
        ),
        "agt_attempts.turn_id, agt_attempts.step, agt_attempts.attempt_no",
    )?;
    assert!(matches!(
        fence_attempt(
            &mut db,
            settled,
            &Attempt {
                idem_key: "wrong",
                ..publish()
            }
        ),
        Err(Error::Conflict)
    ));
    let publishing = fence_attempt(&mut db, settled, &publish())?;
    unique(
        fence_attempt(
            &mut db,
            publishing,
            &Attempt {
                id: "p2",
                step: 3,
                ..publish()
            },
        ),
        "agt_attempts.idem_key",
    )?;
    assert!(matches!(
        settle_attempt(&mut db, publishing, "p", "succeeded", None, None),
        Err(Error::Conflict)
    ));
    let existing = text(&db, "SELECT id FROM agt_messages")?;
    assert!(matches!(
        publish_local_atomic(&mut db, publishing, "p", &existing, "reply"),
        Err(Error::Sqlite(_))
    ));
    assert_eq!(
        text(&db, "SELECT state FROM agt_attempts WHERE id = 'p'")?,
        "fenced"
    );
    assert_eq!(text(&db, "SELECT state FROM agt_turns")?, "publishing");
    publish_local_atomic(&mut db, publishing, "p", "answer", "reply")?;
    drop(db);
    let mut db = open(file.path())?;
    assert_eq!(
        text(&db, "SELECT state FROM agt_attempts WHERE id = 'p'")?,
        "succeeded"
    );
    assert_eq!(
        text(
            &db,
            "SELECT state FROM agt_turns WHERE published_ref = 'answer'"
        )?,
        "completed"
    );
    assert_eq!(
        text(
            &db,
            "SELECT body_ref FROM agt_messages WHERE role = 'assistant' AND seq = 2"
        )?,
        "reply"
    );
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let duplicate = tx.execute(
        "INSERT INTO agt_messages (id, conversation_id, seq, role, body_ref, turn_id, created_at)
         VALUES ('another', 'c', 3, 'assistant', 'reply', 't', CURRENT_TIMESTAMP)",
        [],
    );
    unique(duplicate, "agt_messages.turn_id")?;
    Ok(())
}

#[test]
fn unique_conversation_message_and_turn_keys() -> TestResult {
    let (_file, mut db) = fixture()?;
    create_conversation(&mut db, "other", "tenant", "bot", 1, "v1")?;
    admit_turn_local(&mut db, "c", "second", "later", "policy", "t2", "d2")?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute(
        "UPDATE agt_conversations SET external_ref = 'ref' WHERE id = 'c'",
        [],
    )?;
    tx.execute("UPDATE agt_turns SET state = 'running' WHERE id = 't'", [])?;
    for (sql, key) in [
        (
            "UPDATE agt_conversations SET external_ref = 'ref' WHERE id = 'other'",
            "agt_conversations.tenant_id, agt_conversations.bot_id, agt_conversations.external_ref",
        ),
        (
            "UPDATE agt_messages SET seq = 1 WHERE seq = 2",
            "agt_messages.conversation_id, agt_messages.seq",
        ),
        (
            "UPDATE agt_messages SET source_key = 'trigger' WHERE seq = 2",
            "agt_messages.conversation_id, agt_messages.source_key",
        ),
        (
            "UPDATE agt_turns SET trigger_key = 'trigger' WHERE id = 't2'",
            "agt_turns.bot_id, agt_turns.conversation_key, agt_turns.trigger_key",
        ),
        (
            "UPDATE agt_turns SET state = 'publishing' WHERE id = 't2'",
            "agt_turns.bot_id, agt_turns.conversation_key",
        ),
    ] {
        unique(tx.execute(sql, []), key)?;
    }
    Ok(())
}

#[test]
fn first_verified_profile_is_permanent() -> TestResult {
    let (file, mut db) = fixture()?;
    pin_hash_verification(&mut db, "record", "legacy-2026-09-escaped")?;
    pin_hash_verification(&mut db, "record", "legacy-2026-09-escaped")?;
    assert!(matches!(
        pin_hash_verification(&mut db, "record", "rfc8785-v1"),
        Err(Error::Conflict)
    ));
    assert_eq!(
        text(
            &open(file.path())?,
            "SELECT verified_profile FROM agt_hash_verifications"
        )?,
        "legacy-2026-09-escaped"
    );
    Ok(())
}

#[test]
fn competing_connections_cannot_fence_the_same_version() -> TestResult {
    let (file, mut worker) = fixture()?;
    let mut competitor = open(file.path())?;
    let initial = lease(&mut worker)?;
    let next = fence_attempt(&mut worker, initial, &model())?;
    let retry = Attempt {
        id: "m2",
        attempt_no: 2,
        ..model()
    };
    assert!(matches!(
        fence_attempt(&mut competitor, initial, &retry),
        Err(Error::StaleVersion)
    ));
    unique(
        fence_attempt(&mut competitor, next, &retry),
        "agt_attempts.turn_id, agt_attempts.step",
    )?;
    let settled = settle_attempt(
        &mut worker,
        next,
        "m",
        "failed",
        None,
        Some("refused_before_send"),
    )?;
    fence_attempt(&mut competitor, settled, &retry)?;
    Ok(())
}

#[test]
fn uncertain_publish_never_creates_a_message() -> TestResult {
    let (_file, mut db) = fixture()?;
    let first = lease(&mut db)?;
    let publishing = fence_attempt(&mut db, first, &publish())?;
    let uncertain = settle_attempt(
        &mut db,
        publishing,
        "p",
        "unknown",
        None,
        Some("uncertain_after_send"),
    )?;
    assert!(matches!(
        publish_local_atomic(&mut db, uncertain, "p", "answer", "reply"),
        Err(Error::Conflict)
    ));
    assert_eq!(text(&db, "SELECT state FROM agt_attempts")?, "unknown");
    assert_eq!(
        db.query_row(
            "SELECT count(*) FROM agt_messages WHERE role = 'assistant'",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        0
    );
    Ok(())
}

#[test]
fn reconciliation_blocks_re_lease_and_failure_records_usage_atomically() -> TestResult {
    let (_file, mut db) = fixture()?;
    let turn = lease(&mut db)?;
    let fenced = fence_attempt(
        &mut db,
        turn,
        &Attempt {
            id: "m1",
            step: 1,
            attempt_no: 1,
            kind: "model",
            idem_class: "read_only",
            idem_key: "m1",
            request_hash: "h1",
        },
    )?;
    let mut store = agentools_store_sqlite::SqliteBotStore::open(_file.path())?;
    let failed = store.settle_attempt_with_usage(
        fenced,
        "m1",
        "failed",
        None,
        Some("429"),
        Some(r#"{"tokens_in":12}"#),
        true,
    )?;
    assert_eq!(failed.version, fenced.version + 1);
    assert_eq!(text(&db, "SELECT state FROM agt_turns")?, "failed");
    assert_eq!(
        text(&db, "SELECT usage_json FROM agt_attempts WHERE id = 'm1'")?,
        r#"{"tokens_in":12}"#
    );

    // P1.2 R2: suspended_reconciliation turns must never be re-leased.
    let mut db2 = open(_file.path())?;
    db2.execute(
        "UPDATE agt_turns SET state = 'suspended_reconciliation', lease_until = '2000-01-01T00:00:00.000Z'",
        [],
    )?;
    assert!(matches!(
        acquire_lease(
            &mut db2,
            "t",
            "2026-01-01T00:00:00.000Z",
            "2026-01-01T00:01:00.000Z"
        ),
        Err(Error::LeaseBusy)
    ));
    Ok(())
}

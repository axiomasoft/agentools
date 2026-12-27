//! Connection factory for local filesystems. Never use WAL on NFS or SMB.

use std::{path::Path, time::Duration};

use rusqlite::{Connection, Transaction, TransactionBehavior};

use crate::{Error, Result, migrations};

const DEFAULT_BUSY_TIMEOUT_MS: u64 = 5000;

/// Validate that a database path rejects NUL bytes and SQLite `file:` URIs.
fn validate_path(path: &Path) -> Result<()> {
    if let Some(raw) = path.to_str()
        && (raw.contains('\0') || raw.starts_with("file:"))
    {
        return Err(Error::Conflict);
    }
    Ok(())
}

/// Tighten permissions on local SQLite database files (owner read/write only).
#[cfg(unix)]
fn enforce_private_mode(path: &Path) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    if path == Path::new(":memory:") {
        return Ok(());
    }
    if path.exists() {
        let metadata = std::fs::metadata(path).map_err(|_| Error::Durability)?;
        let mut perms = metadata.permissions();
        perms.set_mode(0o600);
        std::fs::set_permissions(path, perms).map_err(|_| Error::Durability)?;
    }
    Ok(())
}

#[cfg(not(unix))]
fn enforce_private_mode(_path: &Path) -> Result<()> {
    Ok(())
}

/// Open a durable local database and install the bot schema.
pub fn open(path: impl AsRef<Path>) -> Result<Connection> {
    let path = path.as_ref();
    validate_path(path)?;
    let mut db = Connection::open(path)?;
    enforce_private_mode(path)?;
    db.execute_batch(
        "PRAGMA foreign_keys = ON;
         PRAGMA journal_mode = WAL;
         PRAGMA synchronous = FULL;
         PRAGMA trusted_schema = OFF;
         PRAGMA temp_store = MEMORY;
         PRAGMA busy_timeout = 5000;",
    )?;
    let sync: i64 = db.query_row("PRAGMA synchronous", [], |row| row.get(0))?;
    let fk: i64 = db.query_row("PRAGMA foreign_keys", [], |row| row.get(0))?;
    let journal: String = db.query_row("PRAGMA journal_mode", [], |row| row.get(0))?;
    if sync != 2 || fk != 1 || (journal != "wal" && path != Path::new(":memory:")) {
        return Err(Error::Durability);
    }
    migrations::apply(&mut db)?;
    Ok(db)
}

pub(crate) fn write<T>(
    db: &mut Connection,
    operation: impl FnOnce(&Transaction<'_>) -> Result<T>,
) -> Result<T> {
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        // The busy handler may wait for BEGIN, but never retry a statement or COMMIT.
        tx.busy_timeout(Duration::ZERO)?;
        let value = operation(&tx)?;
        tx.commit()?;
        Ok(value)
    }));
    let restore = db.busy_timeout(Duration::from_millis(DEFAULT_BUSY_TIMEOUT_MS));
    match outcome {
        Ok(result) => {
            restore?;
            result
        }
        Err(payload) => std::panic::resume_unwind(payload),
    }
}

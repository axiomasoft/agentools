//! Connection factory for local filesystems. Never use WAL on NFS or SMB.

use std::{path::Path, time::Duration};

use rusqlite::{Connection, Transaction, TransactionBehavior};

use crate::{Error, Result, migrations};

/// Open a durable local database and install the bot schema.
pub fn open(path: impl AsRef<Path>) -> Result<Connection> {
    let path = path.as_ref();
    let mut db = Connection::open(path)?;
    db.execute_batch(
        "PRAGMA foreign_keys = ON;
         PRAGMA journal_mode = WAL;
         PRAGMA synchronous = FULL;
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
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    // The busy handler may wait for BEGIN, but never retry a statement or COMMIT.
    tx.busy_timeout(Duration::ZERO)?;
    let result = operation(&tx).and_then(|value| {
        tx.commit()?;
        Ok(value)
    });
    db.busy_timeout(Duration::from_millis(5000))?;
    result
}

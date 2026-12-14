//! Idempotent installation of the frozen SQLite schema.

use rusqlite::Connection;

use crate::{Result, conn::write};

/// Apply the local bot schema atomically.
pub fn apply(db: &mut Connection) -> Result<()> {
    write(db, |tx| {
        tx.execute_batch(include_str!("../migrations/0001_bot_4tables.sql"))?;
        Ok(())
    })
}

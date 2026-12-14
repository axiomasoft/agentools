//! Durable local conversation, turn and outbound attempt storage.

pub mod conn;
pub mod migrations;
mod store;

pub use store::*;

/// Failures at the local persistence boundary.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// SQLite errors retain the extended constraint or busy code.
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    /// A replay changed immutable inputs, or the requested transition is invalid.
    #[error("Conflict")]
    Conflict,
    /// Another worker has acquired the turn.
    #[error("StaleEpoch")]
    StaleEpoch,
    /// A caller used an obsolete version within the current epoch.
    #[error("StaleVersion")]
    StaleVersion,
    /// Another worker still holds the lease.
    #[error("LeaseBusy")]
    LeaseBusy,
    /// Opening a connection failed its durability checks.
    #[error("SQLite durability settings unavailable")]
    Durability,
}

/// Result of a store operation.
pub type Result<T> = std::result::Result<T, Error>;

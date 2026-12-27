//! History is frozen at admission, even if later messages arrive.
use agentools_store_sqlite::SqliteBotStore;
use serde_json::{Value, json};

/// Read the admitted context without leaking raw database connections.
pub trait HistoryPort {
    /// Messages in sequence order through the inclusive turn cursor.
    fn messages(&self, store: &SqliteBotStore, turn: &str) -> crate::Result<Vec<Value>>;
}

/// SQLite-backed local history.
pub struct LocalHistory;

impl HistoryPort for LocalHistory {
    fn messages(&self, store: &SqliteBotStore, turn: &str) -> crate::Result<Vec<Value>> {
        store
            .history(turn)?
            .into_iter()
            .map(|(_, role, body)| {
                let content = if role == "assistant" {
                    serde_json::from_str(&body)?
                } else {
                    Value::String(body)
                };
                Ok(json!({"role": role, "content": content}))
            })
            .collect()
    }
}

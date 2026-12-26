//! Stable identifiers. Only the host supplies fresh identities.
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

macro_rules! id {
    ($name:ident) => {
        #[doc = concat!("Opaque ", stringify!($name), " on the wire.")]
        #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
        pub struct $name(pub String);
    };
}
id!(TurnId);
id!(AttemptId);
id!(DeliveryId);
id!(ProposalId);
id!(OperationId);
id!(RunId);
id!(InvocationId);

/// Monotonic fencing token assigned by the store.
pub type Epoch = u64;

/// Deterministic AttemptId derivation (Decider never mints random UUIDs!).
pub fn derive_attempt_id(turn_id: &TurnId, step: u32, attempt_no: u32) -> AttemptId {
    let mut hasher = Sha256::new();
    hasher.update(format!(
        "agentools/id;attempt;{};{};{}",
        turn_id.0, step, attempt_no
    ));
    let digest = hex::encode(hasher.finalize());
    let prefix = digest.get(..26).unwrap_or(&digest);
    AttemptId(format!("att_{prefix}"))
}

/// Deterministic single-publication DeliveryId derivation.
pub fn derive_delivery_id(turn_id: &TurnId) -> DeliveryId {
    let mut hasher = Sha256::new();
    hasher.update(format!("agentools/id;publish;{}", turn_id.0));
    let digest = hex::encode(hasher.finalize());
    let prefix = digest.get(..26).unwrap_or(&digest);
    DeliveryId(format!("dlv_{prefix}"))
}

//! Domain-separated receipts. The store owns append-only profile pins.
use crate::jcs::{self, Legacy202609Canonicalizer};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use thiserror::Error;

/// Domain tag required on every new receipt.
pub const HASH_DOMAIN_V1: &str = "agentools/hash;alg=sha256;canon=rfc8785-v1";

/// Explicit canonicalization provenance from the receipt or verification log.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum CanonProfile {
    /// Current write profile.
    #[serde(rename = "rfc8785-v1")]
    Rfc8785V1,
    /// Frozen escaped separators.
    #[serde(rename = "legacy-2026-09-escaped")]
    Legacy202609Escaped,
    /// Historical receipt without a tag.
    #[serde(rename = "legacy-2026-09-untagged")]
    Legacy202609Untagged,
}

/// Receipt validation failures.
#[derive(Debug, PartialEq, Eq, Error)]
pub enum HashError {
    /// Cannot reconstruct the original container type.
    #[error("RECONCILIATION_REQUIRED")]
    ReconciliationRequired,
    /// No permitted digest matched.
    #[error("HASH_MISMATCH")]
    Mismatch,
    /// Invalid application domain.
    #[error("invalid_domain")]
    Domain,
    /// Empty tenant identifier.
    #[error("invalid_tenant")]
    Tenant,
    /// Invalid payload.
    #[error(transparent)]
    Json(#[from] jcs::Error),
}

/// Constant-time byte slice comparison to avoid timing side channels on digests.
pub fn ct_eq(left: &[u8], right: &[u8]) -> bool {
    let max_len = left.len().max(right.len());
    let mut diff = left.len() ^ right.len();
    for i in 0..max_len {
        let a = left.get(i).copied().unwrap_or(0);
        let b = right.get(i).copied().unwrap_or(0);
        diff |= usize::from(a ^ b);
    }
    diff == 0
}

/// Tagged SHA-256 digest of exact bytes.
pub fn digest(bytes: impl AsRef<[u8]>) -> String {
    format!("sha-256:{}", hex::encode(Sha256::digest(bytes)))
}

/// IDE-6/7 exclude only top-level protocol fields from the domain fingerprint.
pub fn arguments_fingerprint(arguments: &Value) -> Result<String, jcs::Error> {
    let mut domain = arguments.clone();
    if let Some(fields) = domain.as_object_mut() {
        fields.remove("_meta");
        fields.remove("confirmation_token");
    }
    Ok(digest(jcs::canonicalize(&domain)?))
}

fn envelope(
    tenant: &str,
    domain: &str,
    payload: &Value,
    legacy: bool,
) -> Result<String, HashError> {
    if tenant.trim().is_empty() {
        return Err(HashError::Tenant);
    }
    if domain.len() > 64
        || !domain.starts_with(|c: char| c.is_ascii_lowercase())
        || !domain
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"._-".contains(&b))
    {
        return Err(HashError::Domain);
    }
    let mut obj = json!({"tenant_id":tenant,"domain":domain,"payload":payload});
    let map = obj.as_object_mut().ok_or(HashError::Domain)?;
    if legacy {
        map.insert("revision".into(), json!("platform/v1"));
        Ok(Legacy202609Canonicalizer::canonicalize(&obj)?)
    } else {
        map.insert("hash_domain".into(), json!(HASH_DOMAIN_V1));
        Ok(jcs::canonicalize(&obj)?)
    }
}

/// Hash a new v1 receipt.
pub fn hash_v1(tenant: &str, domain: &str, payload: &Value) -> Result<String, HashError> {
    Ok(digest(envelope(tenant, domain, payload, false)?))
}

/// Supply the existing pin for this record, then atomically pin the returned
/// profile on first successful reconstruction. Raw receipts retain their tag.
pub fn verify_stored(
    stored_profile: CanonProfile,
    expected: &str,
    tenant: &str,
    domain: &str,
    payload: &Value,
    raw: Option<&[u8]>,
    pin: Option<CanonProfile>,
) -> Result<CanonProfile, HashError> {
    use CanonProfile::*;
    let check = |p| {
        if pin.is_none_or(|old| old == p) {
            Ok(p)
        } else {
            Err(HashError::Mismatch)
        }
    };
    if stored_profile == Legacy202609Untagged {
        if let Some(bytes) = raw {
            return if ct_eq(digest(bytes).as_bytes(), expected.as_bytes()) {
                check(Legacy202609Untagged)
            } else {
                Err(HashError::Mismatch)
            };
        }
        if jcs::detect_php_assoc_collapse_risk(payload) {
            return Err(HashError::ReconciliationRequired);
        }
    }
    for p in [Rfc8785V1, Legacy202609Escaped] {
        if (stored_profile == Legacy202609Untagged || stored_profile == p)
            && pin.is_none_or(|old| old == p)
            && ct_eq(
                digest(envelope(tenant, domain, payload, p == Legacy202609Escaped)?).as_bytes(),
                expected.as_bytes(),
            )
        {
            return Ok(p);
        }
    }
    Err(HashError::Mismatch)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_empty_tenant_and_uses_ct_eq() {
        assert_eq!(hash_v1("", "orders", &json!({})), Err(HashError::Tenant));
        assert!(ct_eq(b"sha-256:abcd", b"sha-256:abcd"));
        assert!(!ct_eq(b"sha-256:abcd", b"sha-256:abce"));
        assert!(!ct_eq(b"sha-256:abcd", b"sha-256:abc"));
    }
}

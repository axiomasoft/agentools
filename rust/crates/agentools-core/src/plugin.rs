//! Static capability manifests and dependency resolution. Authorization stays with the host.
use crate::bot_spec::{name, unique};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// Wire manifest. Only the image digest may be omitted.
#[allow(missing_docs)]
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PluginManifest {
    pub schema_version: String,
    pub id: String,
    pub version: String,
    pub contract: String,
    pub execution_boundary: String,
    pub oci_image_digest: Option<String>,
    pub provides: Vec<String>,
    pub requires: Vec<String>,
    pub optional: Vec<String>,
    pub scope: String,
    pub on_missing: String,
}

fn positive(v: &str) -> bool {
    !v.is_empty() && !v.starts_with('0') && v.bytes().all(|b| b.is_ascii_digit())
}
fn version(v: &str) -> bool {
    let base = if let Some((base, suffix)) = v.split_once('-') {
        if suffix.is_empty()
            || !suffix
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b))
        {
            return false;
        }
        base
    } else {
        v
    };
    base.split('.').count() == 3 && base.split('.').all(|s| s == "0" || positive(s))
}
impl PluginManifest {
    /// Apply the portable manifest schema independently of host support.
    pub fn validate(&self) -> Result<(), &'static str> {
        if self.schema_version != "agentools.plugin_manifest.v1"
            || !self
                .id
                .split_once('.')
                .is_some_and(|(a, b)| name(a, 2, 32, b"_-") && name(b, 2, 48, b"_-"))
        {
            return Err("id");
        }
        if !version(&self.version) {
            return Err("version");
        }
        if !self
            .contract
            .split_once('/')
            .is_some_and(|(a, b)| name(a, 2, 32, b"_-") && positive(b))
        {
            return Err("contract");
        }
        if !matches!(
            self.execution_boundary.as_str(),
            "in_process" | "oci_http_sidecar"
        ) {
            return Err("execution_boundary");
        }
        if self.oci_image_digest.as_ref().is_some_and(|d| {
            !d.strip_prefix("sha256:").is_some_and(|s| {
                s.len() == 64
                    && s.bytes()
                        .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
            })
        }) {
            return Err("oci_image_digest");
        }
        if self.provides.is_empty()
            || !unique(&self.provides)
            || !self.provides.iter().all(|s| name(s, 2, 64, b"_"))
        {
            return Err("provides");
        }
        for list in [&self.requires, &self.optional] {
            if !unique(list) || !list.iter().all(|s| name(s, 2, 64, b"_.-")) {
                return Err("dependencies");
            }
        }
        if !matches!(
            self.scope.as_str(),
            "installation" | "tenant" | "conversation" | "session"
        ) {
            return Err("scope");
        }
        if !matches!(
            self.on_missing.as_str(),
            "fail_closed"
                | "history_unavailable"
                | "voice_unavailable"
                | "retrieval_fallback_exact"
        ) {
            return Err("on_missing");
        }
        Ok(())
    }
}
/// Resolved host bindings, immutable after startup.
#[derive(Debug)]
pub struct PluginRegistry(BTreeMap<String, PluginManifest>);
impl PluginRegistry {
    /// Select providers by contract. Dependencies can refer to an ID or a capability.
    pub fn validate_and_seal(
        manifests: Vec<PluginManifest>,
        selection: &BTreeMap<String, String>,
    ) -> Result<Self, &'static str> {
        let mut ids = BTreeSet::new();
        let mut providers = BTreeMap::new();
        for m in manifests {
            m.validate()?;
            if !ids.insert(m.id.clone()) {
                return Err("duplicate_plugin");
            }
            if !m.contract.ends_with("/1") {
                return Err("unsupported_contract");
            }
            if selection.get(&m.contract).is_some_and(|id| *id != m.id) {
                continue;
            }
            if providers.insert(m.contract.clone(), m).is_some() {
                return Err("provider_conflict");
            }
        }
        if selection.keys().any(|k| !providers.contains_key(k)) {
            return Err("missing_provider");
        }
        let mut resolved = BTreeSet::new();
        let mut remaining: Vec<_> = providers.values().collect();
        while !remaining.is_empty() {
            let count = remaining.len();
            remaining.retain(|m| {
                if !m.requires.iter().all(|d| resolved.contains(d)) {
                    return true;
                }
                resolved.insert(m.id.clone());
                resolved.extend(m.provides.iter().cloned());
                false
            });
            if count == remaining.len() {
                return Err("missing_or_cyclic_dependency");
            }
        }
        Ok(Self(providers))
    }
    /// Resolve a live binding. Missing voice degrades to text, history fails closed.
    pub fn resolve(&self, contract: &str) -> Result<Option<&PluginManifest>, &'static str> {
        match self.0.get(contract) {
            Some(m) => Ok(Some(m)),
            None if contract == "voice/1" => Ok(None),
            None if contract == "history/1" => Err("history_unavailable"),
            None => Err("missing_provider"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn conflicts_cycles_and_optional_voice() -> Result<(), serde_json::Error> {
        let history: PluginManifest = serde_json::from_value(json!({
            "schema_version":"agentools.plugin_manifest.v1","id":"history.primary","version":"1.0.0-beta",
            "contract":"history/1","execution_boundary":"in_process","provides":["history"],
            "requires":[],"optional":[],"scope":"tenant","on_missing":"history_unavailable"
        }))?;
        let mut other = history.clone();
        other.id = "history.secondary".into();
        let selection = BTreeMap::new();
        assert!(
            PluginRegistry::validate_and_seal(vec![history.clone(), other.clone()], &selection)
                .is_err()
        );
        other.requires.push(other.id.clone());
        assert!(PluginRegistry::validate_and_seal(vec![other], &selection).is_err());
        let registry = PluginRegistry::validate_and_seal(vec![history], &selection);
        assert!(
            registry.is_ok_and(|r| matches!(r.resolve("voice/1"), Ok(None))
                && matches!(r.resolve("history/1"), Ok(Some(_))))
        );
        Ok(())
    }
}

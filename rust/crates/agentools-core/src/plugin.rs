//! Static capability manifests and dependency resolution. Authorization stays with the host.
use crate::validate::{name, unique};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use thiserror::Error;

/// Typed errors for [`PluginManifest`] validation and [`PluginRegistry`] resolution.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum PluginError {
    /// Invalid schema version or plugin identifier.
    #[error("id")]
    Id,
    /// Invalid semantic version string.
    #[error("version")]
    Version,
    /// Invalid contract identifier (`name/major`).
    #[error("contract")]
    Contract,
    /// Unsupported execution boundary.
    #[error("execution_boundary")]
    ExecutionBoundary,
    /// Invalid OCI image digest.
    #[error("oci_image_digest")]
    OciImageDigest,
    /// Invalid or duplicate provided capability list.
    #[error("provides")]
    Provides,
    /// Invalid or duplicate required/optional dependency list.
    #[error("dependencies")]
    Dependencies,
    /// Unsupported plugin scope.
    #[error("scope")]
    Scope,
    /// Unsupported `on_missing` policy.
    #[error("on_missing")]
    OnMissing,
    /// Duplicate plugin ID in registry input.
    #[error("duplicate_plugin")]
    DuplicatePlugin,
    /// Unsupported contract major version.
    #[error("unsupported_contract")]
    UnsupportedContract,
    /// Multiple plugins provide the same contract without disambiguating selection.
    #[error("provider_conflict")]
    ProviderConflict,
    /// Selected or required contract provider is missing.
    #[error("missing_provider")]
    MissingProvider,
    /// Required dependency is missing or forms a cycle.
    #[error("missing_or_cyclic_dependency")]
    MissingOrCyclicDependency,
    /// Required `history/1` contract provider is unavailable.
    #[error("history_unavailable")]
    HistoryUnavailable,
}

/// Wire manifest. Only the image digest may be omitted.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PluginManifest {
    /// Schema identifier (`agentools.plugin_manifest.v1`).
    pub schema_version: String,
    /// Dotted plugin identifier (`vendor.plugin`).
    pub id: String,
    /// Semantic version string.
    pub version: String,
    /// Provided contract (`name/major`).
    pub contract: String,
    /// Execution boundary (`in_process` or `oci_http_sidecar`).
    pub execution_boundary: String,
    /// Optional pinned OCI image digest (`sha256:<hex64>`).
    pub oci_image_digest: Option<String>,
    /// Capability names provided by this plugin.
    pub provides: Vec<String>,
    /// Required capability or plugin ID dependencies.
    pub requires: Vec<String>,
    /// Optional capability or plugin ID dependencies.
    pub optional: Vec<String>,
    /// Installation/runtime scope.
    pub scope: String,
    /// Degradation policy when the plugin is absent.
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
    pub fn validate(&self) -> Result<(), PluginError> {
        if self.schema_version != "agentools.plugin_manifest.v1"
            || !self
                .id
                .split_once('.')
                .is_some_and(|(a, b)| name(a, 2, 32, b"_-") && name(b, 2, 48, b"_-"))
        {
            return Err(PluginError::Id);
        }
        if !version(&self.version) {
            return Err(PluginError::Version);
        }
        if !self
            .contract
            .split_once('/')
            .is_some_and(|(a, b)| name(a, 2, 32, b"_-") && positive(b))
        {
            return Err(PluginError::Contract);
        }
        if !matches!(
            self.execution_boundary.as_str(),
            "in_process" | "oci_http_sidecar"
        ) {
            return Err(PluginError::ExecutionBoundary);
        }
        if self.oci_image_digest.as_ref().is_some_and(|d| {
            !d.strip_prefix("sha256:").is_some_and(|s| {
                s.len() == 64
                    && s.bytes()
                        .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
            })
        }) {
            return Err(PluginError::OciImageDigest);
        }
        if self.provides.is_empty()
            || !unique(&self.provides)
            || !self.provides.iter().all(|s| name(s, 2, 64, b"_"))
        {
            return Err(PluginError::Provides);
        }
        for list in [&self.requires, &self.optional] {
            if !unique(list) || !list.iter().all(|s| name(s, 2, 64, b"_.-")) {
                return Err(PluginError::Dependencies);
            }
        }
        if !matches!(
            self.scope.as_str(),
            "installation" | "tenant" | "conversation" | "session"
        ) {
            return Err(PluginError::Scope);
        }
        if !matches!(
            self.on_missing.as_str(),
            "fail_closed"
                | "history_unavailable"
                | "voice_unavailable"
                | "retrieval_fallback_exact"
        ) {
            return Err(PluginError::OnMissing);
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
    ) -> Result<Self, PluginError> {
        let mut ids = BTreeSet::new();
        let mut providers = BTreeMap::new();
        for m in manifests {
            m.validate()?;
            if !ids.insert(m.id.clone()) {
                return Err(PluginError::DuplicatePlugin);
            }
            if !m.contract.ends_with("/1") {
                return Err(PluginError::UnsupportedContract);
            }
            if selection.get(&m.contract).is_some_and(|id| *id != m.id) {
                continue;
            }
            if providers.insert(m.contract.clone(), m).is_some() {
                return Err(PluginError::ProviderConflict);
            }
        }
        if selection.keys().any(|k| !providers.contains_key(k)) {
            return Err(PluginError::MissingProvider);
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
                return Err(PluginError::MissingOrCyclicDependency);
            }
        }
        Ok(Self(providers))
    }

    /// Resolve a live binding. Missing voice degrades to text, history fails closed.
    pub fn resolve(&self, contract: &str) -> Result<Option<&PluginManifest>, PluginError> {
        match self.0.get(contract) {
            Some(m) => Ok(Some(m)),
            None if contract == "voice/1" => Ok(None),
            None if contract == "history/1" => Err(PluginError::HistoryUnavailable),
            None => Err(PluginError::MissingProvider),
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

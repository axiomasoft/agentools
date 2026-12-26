//! Shared identifier and collection validation helpers.
use std::collections::BTreeSet;

/// Returns true if all items are distinct.
pub(crate) fn unique(items: &[String]) -> bool {
    items.iter().collect::<BTreeSet<_>>().len() == items.len()
}

/// Returns true if `b` is lowercase ASCII alphanumeric.
pub(crate) fn alphanumeric(b: u8) -> bool {
    b.is_ascii_lowercase() || b.is_ascii_digit()
}

/// Validates a bounded lowercase ASCII identifier with optional extra bytes.
pub(crate) fn name(s: &str, min: usize, max: usize, extra: &[u8]) -> bool {
    (min..=max).contains(&s.len())
        && s.starts_with(|c: char| c.is_ascii_lowercase())
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || extra.contains(&b))
}

/// Validates a namespaced tool name (`a.b` or `a_b`).
pub(crate) fn tool_name(s: &str) -> bool {
    name(s, 3, 64, b"._") && s.contains(['.', '_']) && s.split(['.', '_']).all(|p| !p.is_empty())
}

/// Validates an extension identifier (`vendor.name`).
pub(crate) fn extension(value: &str) -> bool {
    value.split_once('.').is_some_and(|(prefix, suffix)| {
        prefix
            .as_bytes()
            .first()
            .is_some_and(u8::is_ascii_lowercase)
            && prefix.bytes().all(alphanumeric)
            && !suffix.is_empty()
            && suffix.bytes().all(|b| alphanumeric(b) || b == b'_')
    })
}

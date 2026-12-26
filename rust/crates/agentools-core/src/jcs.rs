//! Strict JSON intake and RFC 8785 serialization.
use serde_json::{Map, Number, Value};
use thiserror::Error;

/// Largest integer interoperable with binary64 readers.
pub const MAX_INT: u64 = (1 << 53) - 1;

/// Maximum nested container depth accepted by default.
pub const MAX_DEPTH: usize = 512;

/// Default maximum input JSON byte length (4 MiB).
pub const MAX_PAYLOAD_BYTES: usize = 4 * 1024 * 1024;

/// Deterministic size and nesting limits for untrusted JSON intake.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PayloadLimit {
    /// Maximum allowed container nesting depth.
    pub max_depth: usize,
    /// Maximum allowed raw UTF-8 byte length.
    pub max_bytes: usize,
}

impl PayloadLimit {
    /// Default strict limit matching v1 protocol rules (512 depth, 4 MiB).
    pub const DEFAULT: Self = Self {
        max_depth: MAX_DEPTH,
        max_bytes: MAX_PAYLOAD_BYTES,
    };

    /// Transport envelope limit (513 depth for member payload budget, 4 MiB).
    pub const ENVELOPE: Self = Self {
        max_depth: MAX_DEPTH + 1,
        max_bytes: MAX_PAYLOAD_BYTES,
    };
}

/// Stable intake and serialization failures.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum Error {
    /// Malformed JSON.
    #[error("invalid_json")]
    Invalid,
    /// Two decoded names in one object coincide.
    #[error("duplicate_object_key")]
    Duplicate,
    /// Integer literal outside the interoperable range.
    #[error("unsafe_integer_range")]
    UnsafeInteger,
    /// A UTF-16 escape has no matching pair.
    #[error("invalid_unicode_surrogate")]
    Surrogate,
    /// More than the allowed nested containers.
    #[error("maximum_depth_exceeded")]
    Depth,
    /// Raw JSON exceeds configured byte limit.
    #[error("payload_too_large")]
    PayloadTooLarge,
}

fn number(n: &Number) -> Result<String, Error> {
    if !n.is_f64() {
        if n.as_i64().is_none_or(|i| i.unsigned_abs() > MAX_INT) {
            return Err(Error::UnsafeInteger);
        }
        return Ok(n.to_string());
    }
    let f = n.as_f64().ok_or(Error::Invalid)?;
    if f == 0.0 {
        return Ok("0".into());
    }
    // serde_json supplies shortest round-trip digits. Apply the ES notation thresholds.
    let encoded = n.to_string();
    let Some((mantissa, exponent)) = encoded.split_once('e') else {
        return Ok(encoded.trim_end_matches(".0").to_owned());
    };
    let exp = exponent.parse::<i32>().map_err(|_| Error::Invalid)?;
    if (-6..21).contains(&exp) {
        return Ok(f.to_string());
    }
    Ok(format!("{}e{exp:+}", mantissa.trim_end_matches(".0")))
}

fn string(s: &str) -> Result<String, Error> {
    serde_json::to_string(s).map_err(|_| Error::Invalid)
}

enum EncodeStep<'a> {
    Value(&'a Value, usize),
    Raw(&'static str),
    Key(String),
}

fn encode_iterative(root: &Value, out: &mut String) -> Result<(), Error> {
    let mut stack = vec![EncodeStep::Value(root, 0)];
    while let Some(step) = stack.pop() {
        match step {
            EncodeStep::Raw(text) => out.push_str(text),
            EncodeStep::Key(k) => {
                out.push_str(&string(&k)?);
                out.push(':');
            }
            EncodeStep::Value(v, depth) => {
                if depth >= MAX_DEPTH && (v.is_array() || v.is_object()) {
                    return Err(Error::Depth);
                }
                match v {
                    Value::Array(a) => {
                        out.push('[');
                        stack.push(EncodeStep::Raw("]"));
                        for (i, item) in a.iter().enumerate().rev() {
                            stack.push(EncodeStep::Value(item, depth + 1));
                            if i > 0 {
                                stack.push(EncodeStep::Raw(","));
                            }
                        }
                    }
                    Value::Object(m) => {
                        let mut keys: Vec<_> = m.keys().collect();
                        keys.sort_unstable_by(|a, b| a.encode_utf16().cmp(b.encode_utf16()));
                        out.push('{');
                        stack.push(EncodeStep::Raw("}"));
                        for (i, k) in keys.into_iter().enumerate().rev() {
                            if let Some(child) = m.get(k) {
                                stack.push(EncodeStep::Value(child, depth + 1));
                                stack.push(EncodeStep::Key(k.clone()));
                                if i > 0 {
                                    stack.push(EncodeStep::Raw(","));
                                }
                            }
                        }
                    }
                    Value::Number(n) => out.push_str(&number(n)?),
                    Value::String(s) => out.push_str(&string(s)?),
                    Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
                    Value::Null => out.push_str("null"),
                }
            }
        }
    }
    Ok(())
}

/// Canonicalize a typed tree. Use [`parse`] for untrusted input.
pub fn canonicalize(value: &Value) -> Result<String, Error> {
    let mut out = String::new();
    encode_iterative(value, &mut out)?;
    Ok(out)
}

/// Frozen profile for verifying historical receipts.
pub struct Legacy202609Canonicalizer;

impl Legacy202609Canonicalizer {
    /// Escape line separators in both member names and values.
    pub fn canonicalize(value: &Value) -> Result<String, Error> {
        Ok(canonicalize(value)?
            .replace('\u{2028}', "\\u2028")
            .replace('\u{2029}', "\\u2029"))
    }
}

/// Iteratively locate empty containers and objects which PHP associative
/// decoding turns into lists.
pub fn detect_php_assoc_collapse_risk(root: &Value) -> bool {
    let mut stack = vec![root];
    while let Some(v) = stack.pop() {
        match v {
            Value::Array(a) => {
                if a.is_empty() {
                    return true;
                }
                stack.extend(a.iter());
            }
            Value::Object(m) => {
                if (0..m.len()).all(|i| m.contains_key(&i.to_string())) {
                    return true;
                }
                stack.extend(m.values());
            }
            _ => {}
        }
    }
    false
}

enum Frame {
    Array(Vec<Value>),
    Object(Map<String, Value>, String),
}

fn take(s: &mut &str, ch: char) -> bool {
    *s = s.trim_start_matches([' ', '\n', '\t', '\r']);
    if let Some(rest) = s.strip_prefix(ch) {
        *s = rest;
        true
    } else {
        false
    }
}

fn contains_lone_surrogate(token: &str) -> bool {
    let mut bytes = token.bytes().skip(1);
    while let Some(b) = bytes.next() {
        if b == b'"' {
            break;
        }
        if b == b'\\' {
            match bytes.next() {
                Some(b'u') => {
                    let hex: String = bytes.by_ref().take(4).map(char::from).collect();
                    if let Ok(unit) = u16::from_str_radix(&hex, 16) {
                        if (0xdc00..=0xdfff).contains(&unit) {
                            return true;
                        }
                        if (0xd800..=0xdbff).contains(&unit) {
                            // Valid only if immediately followed by \uDC00..\uDFFF.
                            if bytes.next() != Some(b'\\') || bytes.next() != Some(b'u') {
                                return true;
                            }
                            let low_hex: String = bytes.by_ref().take(4).map(char::from).collect();
                            if !matches!(u16::from_str_radix(&low_hex, 16), Ok(0xdc00..=0xdfff)) {
                                return true;
                            }
                        }
                    }
                }
                Some(_) => continue,
                None => break,
            }
        }
    }
    false
}

fn quoted(s: &mut &str) -> Result<String, Error> {
    *s = s.trim_start_matches([' ', '\n', '\t', '\r']);
    let mut stream = serde_json::Deserializer::from_str(s).into_iter::<String>();
    let val = stream.next().ok_or(Error::Invalid)?.map_err(|_| {
        if contains_lone_surrogate(s) {
            Error::Surrogate
        } else {
            Error::Invalid
        }
    })?;
    *s = s.get(stream.byte_offset()..).ok_or(Error::Invalid)?;
    Ok(val)
}

fn key(s: &mut &str) -> Result<String, Error> {
    let k = quoted(s)?;
    if !take(s, ':') {
        return Err(Error::Invalid);
    }
    Ok(k)
}

/// Parse JSON without discarding duplicate members or rounding integer literals.
pub fn parse(s: &str) -> Result<Value, Error> {
    parse_with_limits(s, PayloadLimit::DEFAULT)
}

/// Parse a transport object whose individual members each have the full JSON depth budget.
pub fn parse_envelope(s: &str) -> Result<Value, Error> {
    let value = parse_with_limits(s, PayloadLimit::ENVELOPE)?;
    if !value.is_object() {
        return Err(Error::Invalid);
    }
    Ok(value)
}

/// Parse JSON with explicit byte-size and container-depth budgets.
pub fn parse_with_limits(mut s: &str, limit: PayloadLimit) -> Result<Value, Error> {
    if s.len() > limit.max_bytes {
        return Err(Error::PayloadTooLarge);
    }
    let mut stack = Vec::new();
    'next: loop {
        let mut v = if take(&mut s, '[') {
            if stack.len() >= limit.max_depth {
                return Err(Error::Depth);
            }
            if !take(&mut s, ']') {
                stack.push(Frame::Array(vec![]));
                continue;
            }
            Value::Array(vec![])
        } else if take(&mut s, '{') {
            if stack.len() >= limit.max_depth {
                return Err(Error::Depth);
            }
            if !take(&mut s, '}') {
                stack.push(Frame::Object(Map::new(), key(&mut s)?));
                continue;
            }
            Value::Object(Map::new())
        } else if s.starts_with('"') {
            Value::String(quoted(&mut s)?)
        } else {
            let end = s
                .find([',', ']', '}', ' ', '\r', '\n', '\t'])
                .unwrap_or(s.len());
            let token = s.get(..end).ok_or(Error::Invalid)?;
            s = s.get(end..).ok_or(Error::Invalid)?;
            let digits = token.strip_prefix('-').unwrap_or(token);
            if digits.len() >= 16
                && digits.bytes().all(|b| b.is_ascii_digit())
                && !digits.parse::<u64>().is_ok_and(|n| n <= MAX_INT)
            {
                return Err(Error::UnsafeInteger);
            }
            serde_json::from_str(token).map_err(|_| Error::Invalid)?
        };
        while let Some(frame) = stack.pop() {
            match frame {
                Frame::Array(mut a) => {
                    a.push(v);
                    if take(&mut s, ',') {
                        stack.push(Frame::Array(a));
                        continue 'next;
                    }
                    if !take(&mut s, ']') {
                        return Err(Error::Invalid);
                    }
                    v = Value::Array(a);
                }
                Frame::Object(mut m, k) => {
                    m.insert(k, v);
                    if take(&mut s, ',') {
                        let k = key(&mut s)?;
                        if m.contains_key(&k) {
                            return Err(Error::Duplicate);
                        }
                        stack.push(Frame::Object(m, k));
                        continue 'next;
                    }
                    if !take(&mut s, '}') {
                        return Err(Error::Invalid);
                    }
                    v = Value::Object(m);
                }
            }
        }
        return if s.trim_matches([' ', '\r', '\n', '\t']).is_empty() {
            Ok(v)
        } else {
            Err(Error::Invalid)
        };
    }
}

/// Validate raw JSON and return its canonical bytes as UTF-8.
pub fn canonicalize_json(s: &str) -> Result<String, Error> {
    canonicalize(&parse(s)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn iterative_encode_and_collapse_risk_handle_max_depth() -> Result<(), Error> {
        let nested = format!("{}{}", "[".repeat(MAX_DEPTH), "]".repeat(MAX_DEPTH));
        let parsed = parse(&nested)?;
        assert_eq!(canonicalize(&parsed)?, nested);
        assert!(detect_php_assoc_collapse_risk(&parsed));
        let too_deep = format!("{}{}", "[".repeat(MAX_DEPTH + 1), "]".repeat(MAX_DEPTH + 1));
        assert_eq!(parse(&too_deep), Err(Error::Depth));
        Ok(())
    }

    #[test]
    fn escaped_backslash_before_u_is_not_surrogate_and_payload_limit_enforced() -> Result<(), Error>
    {
        let literal = r#""\\uD800""#;
        assert_eq!(parse(literal)?, Value::String(r"\uD800".into()));
        assert_eq!(parse(r#""\uD800""#), Err(Error::Surrogate));
        assert_eq!(parse(r#""\uDC00""#), Err(Error::Surrogate));
        assert_eq!(
            parse_with_limits(
                r#"{"a":1}"#,
                PayloadLimit {
                    max_depth: 4,
                    max_bytes: 3,
                },
            ),
            Err(Error::PayloadTooLarge)
        );
        Ok(())
    }
}

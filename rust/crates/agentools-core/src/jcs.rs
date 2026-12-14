//! Strict JSON intake and RFC 8785 serialization.
use serde_json::{Map, Number, Value};
use thiserror::Error;

/// Largest integer interoperable with binary64 readers.
pub const MAX_INT: u64 = (1 << 53) - 1;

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
    /// More than 512 nested containers.
    #[error("maximum_depth_exceeded")]
    Depth,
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

fn encode(v: &Value, out: &mut String, depth: usize) -> Result<(), Error> {
    if depth >= 512 && (v.is_array() || v.is_object()) {
        return Err(Error::Depth);
    }
    match v {
        Value::Array(a) => {
            out.push('[');
            for (i, item) in a.iter().enumerate() {
                if i > 0 {
                    out.push(',')
                }
                encode(item, out, depth + 1)?;
            }
            out.push(']');
        }
        Value::Object(m) => {
            let mut keys: Vec<_> = m.keys().collect();
            keys.sort_unstable_by(|a, b| a.encode_utf16().cmp(b.encode_utf16()));
            out.push('{');
            for (i, k) in keys.into_iter().enumerate() {
                if i > 0 {
                    out.push(',')
                }
                out.push_str(&string(k)?);
                out.push(':');
                encode(&m[k], out, depth + 1)?;
            }
            out.push('}');
        }
        Value::Number(n) => out.push_str(&number(n)?),
        Value::String(s) => out.push_str(&string(s)?),
        Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        Value::Null => out.push_str("null"),
    }
    Ok(())
}

/// Canonicalize a typed tree. Use parse for untrusted input.
pub fn canonicalize(value: &Value) -> Result<String, Error> {
    let mut out = String::new();
    encode(value, &mut out, 0)?;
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

/// Locate empty containers and objects which PHP associative decoding turns into lists.
pub fn detect_php_assoc_collapse_risk(v: &Value) -> bool {
    match v {
        Value::Array(a) => a.is_empty() || a.iter().any(detect_php_assoc_collapse_risk),
        Value::Object(m) => {
            (0..m.len()).all(|i| m.contains_key(&i.to_string()))
                || m.values().any(detect_php_assoc_collapse_risk)
        }
        _ => false,
    }
}

// Parse scalars independently so integer lexemes cannot silently overflow to f64.
// Container framing is iterative to support the full depth on small worker stacks.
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
fn quoted(s: &mut &str) -> Result<String, Error> {
    *s = s.trim_start_matches([' ', '\n', '\t', '\r']);
    let mut stream = serde_json::Deserializer::from_str(s).into_iter::<String>();
    let val = stream.next().ok_or(Error::Invalid)?.map_err(|_| {
        // serde_json diagnoses a dangling high surrogate as a missing escape.
        // Inspect only this token, ignoring literal escaped backslashes.
        let mut bytes = s.bytes().skip(1);
        while let Some(b) = bytes.next() {
            if b == b'"' {
                break;
            }
            if b == b'\\' && bytes.next() == Some(b'u') {
                let hex = bytes.by_ref().take(4).map(char::from).collect::<String>();
                if matches!(u16::from_str_radix(&hex, 16), Ok(0xd800..=0xdfff)) {
                    return Error::Surrogate;
                }
            }
        }
        Error::Invalid
    })?;
    *s = &s[stream.byte_offset()..];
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
    parse_with_limit(s, 512)
}

/// Parse a transport object whose individual members each have the full JSON depth budget.
pub fn parse_envelope(s: &str) -> Result<Value, Error> {
    let value = parse_with_limit(s, 513)?;
    if !value.is_object() {
        return Err(Error::Invalid);
    }
    Ok(value)
}

fn parse_with_limit(mut s: &str, max_depth: usize) -> Result<Value, Error> {
    let mut stack = Vec::new();
    'next: loop {
        let mut v = if take(&mut s, '[') {
            if stack.len() >= max_depth {
                return Err(Error::Depth);
            }
            if !take(&mut s, ']') {
                stack.push(Frame::Array(vec![]));
                continue;
            }
            Value::Array(vec![])
        } else if take(&mut s, '{') {
            if stack.len() >= max_depth {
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
            let token = &s[..end];
            s = &s[end..];
            let digits = token.strip_prefix('-').unwrap_or(token);
            if digits.len() >= 16
                && digits.bytes().all(|b| b.is_ascii_digit())
                && digits.parse::<u64>().map_or(true, |n| n > MAX_INT)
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
                    v = Value::Array(a)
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
                    v = Value::Object(m)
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

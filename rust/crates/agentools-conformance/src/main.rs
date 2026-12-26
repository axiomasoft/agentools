//! AgenTools NDJSON stdio adapter, harness protocol 1.1.
#![forbid(unsafe_code)]
mod behavior;

use agentools_core::{
    hash::arguments_fingerprint,
    jcs,
    lifecycle::{EventEnvelope, fold},
    tool::{ToolDescriptor, descriptor_digest},
};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::io::{self, BufRead, Write};

#[derive(Default)]
struct Harness {
    started: bool,
    fixed_clock: Option<String>,
    fixed_seed: Option<String>,
    golden: BTreeMap<String, Value>,
}
fn field<'a>(v: &'a Value, k: &str) -> &'a Value {
    v.get(k).unwrap_or(&Value::Null)
}
fn text<'a>(v: &'a Value, k: &str) -> Result<&'a str, String> {
    field(v, k).as_str().ok_or_else(|| format!("missing {k}"))
}
fn set_field(v: &mut Value, k: &str, val: Value) {
    if let Some(obj) = v.as_object_mut() {
        obj.insert(k.to_owned(), val);
    }
}
fn result(id: &str, outcome: &str) -> Value {
    json!({"type":"result","vector_id":id,"outcome":outcome,"final_state":outcome})
}
impl Harness {
    fn handle(
        &mut self,
        msg: Value,
        exchange: &mut behavior::Exchange<'_>,
    ) -> Result<Option<Value>, String> {
        match text(&msg, "type")? {
            "start"
                if field(&msg, "spec_rev") == "v1"
                    && field(&msg, "harness_protocol_version") == "1.1" =>
            {
                *self = Self {
                    started: true,
                    ..Self::default()
                };
                return Ok(Some(
                    json!({"type":"ready","sdk":"agentools-core","spec_rev":"v1","declared_level":"L1"}),
                ));
            }
            _ if !self.started => return Err("expected start for protocol 1.1 and spec v1".into()),
            "config" => {
                self.fixed_clock = field(&msg, "fixed_clock").as_str().map(str::to_owned);
                self.fixed_seed = field(&msg, "fixed_seed").as_str().map(str::to_owned);
            }
            "golden_pair" => {
                let id = text(&msg, "vector_id")?.to_owned();
                text(&msg, "golden")?;
                if msg.get("input").is_none() {
                    return Err("missing input".into());
                }
                self.golden.insert(id, msg);
            }
            "run" => {
                let id = text(&msg, "vector_id")?;
                let vector = msg
                    .get("vector")
                    .filter(|v| v.is_object())
                    .ok_or("malformed run")?;
                if vector.get("given").is_some() || vector.get("script").is_some() {
                    let clock = self.fixed_clock.as_deref().ok_or("missing fixed_clock")?;
                    return behavior::run(id, vector, clock, exchange).map(Some);
                }
                let response = self.run(id, vector).unwrap_or_else(|code| {
                    let mut out = result(id, "failed");
                    set_field(&mut out, "error_code", json!(code));
                    out
                });
                return Ok(Some(response));
            }
            _ => return Err("unknown harness message".into()),
        }
        Ok(None)
    }
    fn run(&self, id: &str, vector: &Value) -> Result<Value, String> {
        let mut out = result(id, "completed");
        if let Some(pair) = self.golden.get(id) {
            let raw = text(pair, "golden")?;
            let (golden, suffix) = if let Some(s) = raw.strip_suffix("\r\n") {
                (s, "\r\n")
            } else if let Some(s) = raw.strip_suffix('\n') {
                (s, "\n")
            } else {
                (raw, "")
            };
            let input = field(pair, "input");
            let computed = if golden.starts_with("sha-256:") {
                arguments_fingerprint(input)
            } else {
                jcs::canonicalize(input)
            }
            .map_err(|e| e.to_string())?;
            if computed != golden {
                out = result(id, "failed")
            }
            set_field(&mut out, "canonical", json!(format!("{computed}{suffix}")));
            set_field(&mut out, "canonical_golden", json!(raw));
        } else if let Some(events) = vector
            .get("events")
            .or_else(|| field(vector, "input").get("events"))
        {
            let journal: Vec<EventEnvelope> =
                serde_json::from_value(events.clone()).map_err(|_| "invalid_envelope")?;
            let chain = field(vector, "chain_enabled") == true
                || journal.iter().any(|e| e.prev_hash.is_some());
            let state = fold(&journal, chain).map_err(|e| e.to_string())?;
            set_field(&mut out, "final_state", json!(state.status));
        } else if let Some(descriptor) = vector.get("descriptor") {
            let tool: ToolDescriptor =
                serde_json::from_value(descriptor.clone()).map_err(|_| "invalid_descriptor")?;
            set_field(
                &mut out,
                "descriptor_digest",
                json!(descriptor_digest(&tool).map_err(|e| e.to_string())?),
            );
        } else if let Some(input) = vector.get("input") {
            set_field(
                &mut out,
                "canonical",
                json!(jcs::canonicalize(input).map_err(|e| e.to_string())?),
            );
        } else {
            return Err("unsupported_vector".into());
        }
        Ok(out)
    }
}
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut harness = Harness::default();
    let mut stdout = io::stdout().lock();
    let mut lines = io::stdin().lock().lines();
    while let Some(line) = lines.next() {
        // Expose the stable intake code instead of the Rust enum's debug name.
        let msg = jcs::parse_envelope(&line?).map_err(|error| error.to_string())?;
        if field(&msg, "type") == "stop" {
            break;
        }
        let mut exchange = |frame: Value| {
            writeln!(stdout, "{frame}")
                .and_then(|_| stdout.flush())
                .map_err(|e| e.to_string())?;
            if field(&frame, "type") == "event" {
                return Ok(Value::Null);
            }
            let reply = lines
                .next()
                .ok_or("missing probe_result")?
                .map_err(|e| e.to_string())?;
            jcs::parse_envelope(&reply).map_err(|e| e.to_string())
        };
        if let Some(out) = harness.handle(msg, &mut exchange)? {
            writeln!(stdout, "{out}")?;
            stdout.flush()?;
        }
    }
    Ok(())
}

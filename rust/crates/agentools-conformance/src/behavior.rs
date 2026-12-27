//! Per-run protocol 1.1 driver. The runner owns observations and supplies tool results.
mod action;
mod boundaries;
mod journal;
mod scenario;
mod tasks;

use super::{field, result, set_field, text};
use serde_json::{Value, json};

pub(super) type Exchange<'a> = dyn FnMut(Value) -> Result<Value, String> + 'a;
type Reply = Result<Value, String>;

fn list(v: &Value) -> &[Value] {
    v.as_array().map(Vec::as_slice).unwrap_or_default()
}

struct Driver<'a, 'io> {
    id: &'a str,
    rule: &'a str,
    given: &'a Value,
    state: &'a Value,
    script: &'a [Value],
    clock: &'a str,
    seq: usize,
    probes: usize,
    exchange: &'a mut Exchange<'io>,
}

pub(super) fn run(id: &str, v: &Value, clock: &str, exchange: &mut Exchange<'_>) -> Reply {
    let given = field(v, "given");
    if field(v, "spec_rev") != "v1" || !given.is_object() {
        return Err("invalid behavior vector".into());
    }
    let script = field(v, "script").as_array().ok_or("missing script")?;
    let rule = list(field(v, "spec_rule_ids"))
        .first()
        .and_then(Value::as_str)
        .ok_or("missing rule")?;
    let state = field(given, "driver_state");
    let mut driver = Driver {
        id,
        rule,
        given,
        state,
        script,
        clock,
        seq: 0,
        probes: 0,
        exchange,
    };
    if rule.starts_with("SCN-") || field(given, "scenario").is_object() {
        return driver.scenario(field(given, "scenario"));
    }
    if field(state, "audit_export").is_object() {
        return driver.audit();
    }
    if field(state, "principals").is_object() {
        return driver.authorize();
    }
    if field(state, "credentials").is_array() || field(state, "provenance").is_array() {
        return driver.boundary();
    }
    if field(state, "journal").is_array() || field(state, "effects").is_array() {
        return driver.journal();
    }
    if let Some(task) = script.iter().find_map(|s| s.get("task_message")) {
        return driver.task(task);
    }
    if rule.starts_with("LOP-") {
        return driver.long_operation();
    }
    driver.action()
}

impl<'a> Driver<'a, '_> {
    fn call(&self) -> Result<&'a Value, String> {
        self.script
            .iter()
            .find_map(|s| field(s, "llm_stub").get("toolCall"))
            .ok_or_else(|| "missing tool call".into())
    }

    fn descriptor(&self, call: &Value) -> Result<&'a Value, String> {
        list(field(self.given, "tools"))
            .iter()
            .find(|t| field(t, "name") == field(call, "tool"))
            .ok_or_else(|| "undeclared tool".into())
    }

    fn finish(&self, state: &str) -> Reply {
        let mut out = result(self.id, "completed");
        set_field(&mut out, "final_state", json!(state));
        Ok(out)
    }

    fn error(&self, state: &str, code: &str) -> Reply {
        let mut out = self.finish(state)?;
        set_field(&mut out, "error", json!({"code":code}));
        Ok(out)
    }

    fn event(&mut self, kind: &str, payload: Value) -> Result<(), String> {
        self.emit(json!({"kind":kind,"payload":payload}))
    }

    fn emit(&mut self, mut frame: Value) -> Result<(), String> {
        set_field(&mut frame, "type", json!("event"));
        set_field(&mut frame, "vector_id", json!(self.id));
        self.seq += 1;
        if frame.get("seq").is_none() {
            set_field(&mut frame, "seq", json!(self.seq));
            set_field(&mut frame, "expected_prev_seq", json!(self.seq - 1));
            set_field(&mut frame, "event_version", json!(1));
            set_field(&mut frame, "spec_rev", json!("v1"));
        }
        (self.exchange)(frame)?;
        Ok(())
    }

    fn fail(&mut self, payload: Value) -> Reply {
        self.event("action_failed", payload)?;
        self.finish("failed")
    }

    fn probe(&mut self, kind: &str, suffix: &str, operation: Value) -> Reply {
        let probe_id = format!(
            "{}_{}",
            self.rule.to_ascii_lowercase().replace('-', "_"),
            suffix
        );
        let mut reply = (self.exchange)(
            json!({"type":"probe_call","vector_id":self.id,"probe_kind":kind,"probe_id":probe_id,"operation":operation}),
        )?;
        if field(&reply, "type") != "probe_result"
            || field(&reply, "vector_id") != self.id
            || field(&reply, "probe_id").as_str() != Some(probe_id.as_str())
            || !field(&reply, "probe_result").is_object()
        {
            return Err("invalid probe_result".into());
        }
        reply
            .get_mut("probe_result")
            .map(Value::take)
            .ok_or_else(|| "invalid probe_result".into())
    }

    fn tool(&mut self, name: &Value, phase: &str, args: &Value) -> Reply {
        self.probes += 1;
        let mut response = self.probe(
            "tool_boundary",
            &format!("tool_{}", self.probes),
            json!({"tool":name,"phase":phase,"args":args}),
        )?;
        response
            .get_mut("tool_result")
            .map(Value::take)
            .ok_or_else(|| "missing tool_result".into())
    }

    fn spy(&mut self, call: &Value, phase: &str, route: &str, actors: Vec<&Value>) -> Reply {
        let allowed = route != "blocked";
        let ids: Vec<_> = call
            .get("call_id")
            .filter(|_| allowed)
            .into_iter()
            .collect();
        self.probe(
            "tool_boundary",
            "tool_spy",
            json!({"tool":field(call, "tool"),"phase":phase,"args":field(call, "args"),
            "calls":u8::from(allowed),"route":route,"actor_ids":actors,"call_ids":ids,"credential_ids":[]}),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vector() -> Value {
        json!({
            "spec_rev":"v1","spec_rule_ids":["CNF-2"],
            "given":{"tools":[{"name":"update","_meta":{"dev.agentools/action":{"side_effect":"write"}}}]},
            "script":[{"llm_stub":{"toolCall":{"tool":"update","args":{"value":"new"}}}},{"approval":"approve"}]
        })
    }

    fn reply(frame: &Value, result: Value) -> Value {
        json!({"type":"probe_result","vector_id":field(frame, "vector_id"),"probe_id":field(frame, "probe_id"),
               "probe_result":{"tool_result":result}})
    }

    #[test]
    fn replies_must_match_the_outstanding_probe() {
        for name in ["type", "vector_id", "probe_id", "probe_result"] {
            let actual = run("unknown", &vector(), "now", &mut |frame| {
                let mut response = reply(&frame, Value::Null);
                set_field(&mut response, name, json!("other"));
                Ok(response)
            });
            assert_eq!(actual, Err("invalid probe_result".to_owned()));
        }
    }

    #[test]
    fn runs_are_isolated_and_follow_script_and_probe_results() -> Result<(), String> {
        let mut v = vector();
        for (decision, denied, state, count) in [
            ("approve", false, "completed", 2),
            ("reject", false, "rejected", 1),
            ("approve", true, "failed", 1),
        ] {
            let slot = v
                .pointer_mut("/script/1/approval")
                .ok_or("missing approval")?;
            *slot = json!(decision);
            let mut probes = Vec::new();
            let out = run("same", &v, "now", &mut |frame| {
                if field(&frame, "type") == "probe_call" {
                    assert_eq!(frame.pointer("/operation/args/value"), Some(&json!("new")));
                    probes.push(field(&frame, "probe_id").clone());
                }
                Ok(reply(
                    &frame,
                    json!({"is_error":denied,"code":"demo.refused"}),
                ))
            })?;
            assert_eq!(probes.len(), count);
            assert_eq!(probes.first(), Some(&json!("cnf_2_tool_1")));
            assert_eq!(field(&out, "final_state"), state);
            assert_eq!(field(&out, "outcome"), "completed");
            assert!(out.get("observations").is_none());
            if denied {
                assert_eq!(out.pointer("/error/code"), Some(&json!("demo.refused")));
            }
        }
        Ok(())
    }

    #[test]
    fn approval_before_proposal_cannot_authorize_commit() -> Result<(), String> {
        let mut v = vector();
        v.get_mut("script")
            .and_then(Value::as_array_mut)
            .ok_or("missing script")?
            .reverse();
        let out = run("early", &v, "now", &mut |frame| {
            assert_ne!(frame.pointer("/operation/phase"), Some(&json!("commit")));
            Ok(reply(&frame, Value::Null))
        })?;
        assert_eq!(field(&out, "final_state"), "awaiting_confirmation");
        Ok(())
    }

    #[test]
    fn changed_arguments_prevent_commit() -> Result<(), String> {
        let mut v = vector();
        let slot = v
            .pointer_mut("/script/1/approval")
            .ok_or("missing approval")?;
        *slot = json!({"decision":"approve","args_override":{"value":"changed"}});
        let out = run("renamed", &v, "now", &mut |frame| {
            assert_ne!(frame.pointer("/operation/phase"), Some(&json!("commit")));
            Ok(reply(&frame, Value::Null))
        })?;
        assert_eq!(
            out.pointer("/error/code"),
            Some(&json!("agentools.precondition.confirmation_args_mismatch"))
        );
        Ok(())
    }
}

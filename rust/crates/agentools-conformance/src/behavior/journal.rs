use super::{Driver, Reply, field, list, set_field};
use agentools_core::lifecycle::{EventEnvelope, fold};
use serde_json::{Value, json};

// The PHP harness decodes behavior objects associatively. Restore the
// envelope's object-valued payload before computing its RFC 8785 digest.
fn decode(raw: &Value) -> Result<EventEnvelope, String> {
    let mut event: EventEnvelope =
        serde_json::from_value(raw.clone()).map_err(|e| e.to_string())?;
    if event.payload == json!([]) {
        event.payload = json!({})
    }
    Ok(event)
}

impl Driver<'_, '_> {
    fn project(&mut self, state: &str, kinds: &[&str], reads: u8, attempts: u8) -> Reply {
        let ids: Vec<_> = list(field(self.state, "journal"))
            .iter()
            .map(|e| field(e, "event_id"))
            .collect();
        let reply=self.probe("journal_projection","journal_spy",json!({"state":state,"source_event_ids":ids,
            "emitted_event_kinds":kinds,"source_unchanged":true,"journal_reads":reads,"append_attempts":attempts}))?;
        if list(field(&reply, "journal")) != list(field(self.state, "journal")) {
            return Err("journal changed during projection".into());
        }
        self.finish(state)
    }

    pub(super) fn journal(&mut self) -> Reply {
        let d = self.state;
        let call = self.call()?;
        if let Some(registry) = list(field(d, "effects"))
            .first()
            .and_then(|e| e.get("effects"))
            .and_then(Value::as_object)
        {
            let effect = registry
                .values()
                .find(|e| field(e, "tool_name") == field(call, "tool"))
                .ok_or("missing effect")?;
            let id = field(effect, "effect_id");
            if field(effect, "status") == "confirmed" {
                self.event(
                    "effect_confirmed",
                    json!({"effect_id":id,"recovery_decision":"already_confirmed"}),
                )?;
                return self.finish("completed");
            }
            self.event(
                "effect_requested",
                json!({"effect_id":id,"registry_reread":true}),
            )?;
            if field(effect, "status") == "failed" {
                self.tool(field(call, "tool"), "commit", field(call, "args"))?;
            }
            return self.project("completed", &["effect_requested"], 1, 1);
        }
        let source = list(field(d, "journal"));
        let mut events = source.iter().map(decode).collect::<Result<Vec<_>, _>>()?;
        let first = events.first().ok_or("empty journal")?;
        // ALC guard probes can supply a fragment beginning at the terminal
        // or epoch fence. Check ordering before requiring a full lifecycle.
        for (i, e) in events.iter().enumerate() {
            if i > 0
                && events.get(i - 1).is_some_and(|prev| {
                    matches!(
                        prev.kind.as_str(),
                        "action_completed" | "action_cancelled" | "action_failed"
                    )
                })
            {
                return self.fail(json!({"reason":"terminal_action"}));
            }
            if e.seq != i as u64 + 1 {
                return self
                    .fail(json!({"reason":"sequence_gap","expected_seq":i+1,"actual_seq":e.seq}));
            }
            if e.expected_prev_seq != i as u64 {
                self.event("action_failed", json!({"reason":"version_conflict"}))?;
                return self.error("failed", "agentools.conflict.version_conflict");
            }
        }
        let chain =
            events.iter().any(|e| e.prev_hash.is_some()) || field(d, "chain_enabled") == true;
        if chain {
            let mut previous = None;
            for e in &events {
                if e.prev_hash != previous {
                    return self.project("failed", &[], 1, 0);
                }
                previous = Some(e.record_hash().map_err(|e| e.to_string())?);
            }
        }
        if first.kind == "input_recorded" {
            let mut replay = call.clone();
            if let Some(args) = replay.get_mut("args") {
                set_field(args, "value", field(&first.payload, "value").clone());
            }
            self.spy(&replay, "prepare", "default", vec![])?;
            return self.project("completed", &[], 1, 0);
        }
        if first.kind == "epoch_started" {
            let epoch = field(&first.payload, "epoch")
                .as_u64()
                .ok_or("missing epoch")?;
            if let Some(effect) = events.get(1) {
                if effect.epoch != Some(epoch) {
                    return self.fail(json!({"reason":"stale_epoch","event_epoch":effect.epoch,"current_epoch":epoch}));
                }
                if let Some(second) = source.get(1) {
                    self.emit(second.clone())?;
                }
                self.tool(field(call, "tool"), "prepare", field(call, "args"))?;
            } else if self.rule == "ALC-26" {
                self.event("epoch_started", json!({"epoch":epoch+1}))?;
                return self.project("completed", &["epoch_started"], 1, 1);
            }
            return self.project("completed", &[], 1, 0);
        }
        let append = field(d, "append_probe");
        let mut reads = 1;
        let attempts = u8::from(append.is_object());
        if append.is_object() {
            let mut proposed = decode(field(append, "attempted_event"))?;
            let stored = field(append, "storage_last_seq")
                .as_u64()
                .ok_or("missing storage version")?;
            if stored != proposed.expected_prev_seq {
                if !matches!(self.rule, "ALC-22" | "ALC-23") || stored != events.len() as u64 {
                    return self.project("failed", &[], reads, attempts);
                }
                // Retry from a fresh fold of the immutable source.
                let current = fold(&events, chain).map_err(|e| e.to_string())?;
                reads += 1;
                proposed.expected_prev_seq = current.seq;
                proposed.seq = current.seq + 1;
            }
            events.push(proposed);
        }
        // Normalize the compact ALC-36 input only after verifying the original chain.
        if let Some(e) = events
            .last_mut()
            .filter(|e| e.kind == "input_recorded" && e.payload.get("input").is_some())
        {
            e.payload = json!({"name":"input","value":field(&e.payload, "input")});
        }
        let Ok(state) = fold(&events, chain) else {
            return self.project("failed", &[], reads, attempts);
        };
        if matches!(self.rule, "ALC-6" | "ALC-7" | "ALC-21") {
            if self.rule == "ALC-7"
                && events
                    .windows(2)
                    .any(|p| matches!((p.first(), p.get(1)), (Some(a), Some(b)) if a.ts > b.ts))
            {
                return self.fail(json!({"reason":"timestamp_used_as_order"}));
            }
            for event in source {
                self.emit(event.clone())?;
            }
            self.tool(field(call, "tool"), "prepare", field(call, "args"))?;
            return self.finish("completed");
        }
        let status = json!(state.status);
        self.project(status.as_str().unwrap_or("created"), &[], reads, attempts)
    }
}

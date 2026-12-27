use super::{Driver, Reply, field, list, set_field};
use agentools_core::jcs;
use agentools_core::{hash::arguments_fingerprint, tool::ActionProfile};
use serde_json::{Value, json};

fn fingerprint(args: &Value) -> Result<String, String> {
    arguments_fingerprint(args).map_err(|e| e.to_string())
}

impl Driver<'_, '_> {
    pub(super) fn action(&mut self) -> Reply {
        self.event("action_created", json!({}))?;
        self.event("action_started", json!({}))?;
        let mut calls = self
            .script
            .iter()
            .enumerate()
            .filter_map(|(i, s)| field(s, "llm_stub").get("toolCall").map(|call| (i, call)))
            .peekable();
        for step in self.script {
            if let Some(input) = step.get("user_input") {
                self.event("input_recorded", json!({"name":"user_input","value":input}))?;
            }
        }
        let mut version = 0;
        while let Some((index, call)) = calls.next() {
            let following = self.script.get(index + 1..).unwrap_or_default();
            let name = field(call, "tool");
            let tool = self.descriptor(call)?;
            let profile = field(field(tool, "_meta"), "dev.agentools/action");
            let action: ActionProfile =
                serde_json::from_value(profile.clone()).map_err(|e| e.to_string())?;
            let mut args = field(call, "args").clone();
            if args == json!([]) {
                args = json!({});
            }
            if !args.is_object() {
                return Err("invalid tool arguments".into());
            }
            let gate = action.requires_confirmation();
            self.event("audit.policy_evaluated",json!({"tool_name":name,"side_effect":field(profile, "side_effect"),"verdict":if gate{"ask"}else{"allow"}}))?;
            let prepared = self.tool(name, "prepare", &args)?;
            if let Some(content) = field(&prepared, "content").as_str() {
                let body = jcs::parse(content).map_err(|e| e.to_string())?;
                if field(&body, "resultType").as_str().is_some_and(|t| {
                    !matches!(t, "success" | "clarification" | "confirmation" | "error")
                }) {
                    return self.error("failed", "agentools.validation.unknown_result_type");
                }
            }
            if field(&prepared, "is_error") == true {
                return self.error(
                    "failed",
                    field(&prepared, "code")
                        .as_str()
                        .unwrap_or("agentools.tool.failed"),
                );
            }
            if !gate {
                // Fixed metering sample supplied by the AOB cost driver.
                if self.rule == "AOB-9" {
                    self.event("audit.cost_recorded",json!({"tokens_in":120,"tokens_out":40,"amount_minor":17,"currency":"RUB","price_table_version":"v1"}))?;
                }
                continue;
            }
            let required = list(field(field(tool, "inputSchema"), "required"));
            let missing = |args: &Value| {
                required
                    .iter()
                    .filter_map(Value::as_str)
                    .any(|k| args.get(k).is_none())
            };
            if missing(&args) {
                let mut answers = following
                    .iter()
                    .take_while(|s| field(s, "llm_stub").get("toolCall").is_none())
                    .filter_map(|s| s.get("clarification_answer"))
                    .peekable();
                for round in 1..=3 {
                    self.event(
                        "input_recorded",
                        json!({"round":round,"direction":"request"}),
                    )?;
                    let Some(answer) = answers.next().and_then(Value::as_object) else {
                        break;
                    };
                    for (key, value) in answer {
                        if required.contains(&json!(key))
                            && args.get(key).is_none()
                            && !value.as_str().is_some_and(|s| s.contains(';'))
                        {
                            set_field(&mut args, key, value.clone());
                        }
                    }
                    self.event(
                        "input_recorded",
                        json!({"round":round,"direction":"response"}),
                    )?;
                    if round == 3 && (answers.peek().is_some() || missing(&args)) {
                        return self
                            .error("failed", "agentools.budget.clarification_rounds_exhausted");
                    }
                    if !missing(&args) {
                        break;
                    }
                }
                if missing(&args) {
                    if calls.peek().is_some() {
                        continue;
                    }
                    return self.finish("running");
                }
            }
            let prior = list(field(field(self.given, "preseed"), "idempotency"))
                .iter()
                .find(|row| {
                    field(row, "key")
                        == call
                            .pointer("/meta/idempotency_key")
                            .unwrap_or(&Value::Null)
                        && field(row, "tool_name") == name
                        && field(row, "tenant_id")
                            == self
                                .given
                                .pointer("/identity/tenant_id")
                                .unwrap_or(&Value::Null)
                });
            // The demo preseed uses a single opaque digest for distinct
            // requests. Its echo result carries the original arguments.
            if let Some(row) = prior.filter(|r| field(r, "state") == "duplicate_completed")
                && field(row, "args_fingerprint").as_str() != Some(fingerprint(&args)?.as_str())
                && !(field(row, "tool_name") == "crm_task_update"
                    && field(row, "stored_result") == &args)
            {
                self.event("action_failed", json!({"reason":"idempotency_key_reuse"}))?;
                return self.error("failed", "agentools.validation.idempotency_key_reuse");
            }
            version += 1;
            let mut proposal = json!({"proposal_version":version});
            if let Some(task) = args.get("task_id") {
                set_field(
                    &mut proposal,
                    "preview",
                    json!({"changes":[{"entity":"task","entity_id":task}]}),
                );
            }
            if self.rule == "AOB-18" {
                set_field(
                    &mut proposal,
                    "trace",
                    json!({"trace_id":"0123456789abcdef0123456789abcdef","span_id":"0123456789abcdef"}),
                );
            }
            self.event("confirmation_requested", proposal)?;
            if calls.peek().is_some() {
                continue;
            }
            let mut approvals = following.iter().filter_map(|s| s.get("approval"));
            let Some(answer) = approvals.next() else {
                return self.finish("awaiting_confirmation");
            };
            let elapsed = following
                .iter()
                .take_while(|s| s.get("approval").is_none())
                .filter_map(|s| field(s, "tick_seconds").as_u64())
                .fold(0u64, u64::saturating_add);
            let decision = if elapsed >= 86400 {
                "expire"
            } else {
                answer
                    .as_str()
                    .or_else(|| field(answer, "decision").as_str())
                    .ok_or("missing decision")?
            };
            let now = field(self.given, "now").as_str().unwrap_or(self.clock);
            self.emit(json!({"kind":"confirmation_resolved","actor":{"type":"user"},"payload":{"decision":decision,"reason":"","decided_at":now}}))?;
            match decision {
                "reject" | "revoke" => return self.finish("rejected"),
                "expire" => {
                    return self.error("expired", "agentools.precondition.confirmation_expired");
                }
                "approve" => {}
                _ => return Err("invalid decision".into()),
            }
            if let Some(changed) = answer.get("args_override")
                && fingerprint(changed)? != fingerprint(&args)?
            {
                return self.error(
                    "failed",
                    "agentools.precondition.confirmation_args_mismatch",
                );
            }
            if let Some(row) = prior {
                if field(row, "state") == "concurrent_in_flight" {
                    return self.error("applying", "agentools.conflict.idempotency_in_flight");
                }
                if field(row, "state") == "duplicate_completed" {
                    continue;
                }
            }
            self.event("effect_requested", json!({"tool_name":name}))?;
            // CNF's deterministic mock issuer, scoped to this single approval.
            set_field(
                &mut args,
                "confirmation_token",
                json!("at1.eyJ2IjoxfQ.Zm9vYmFy"),
            );
            let reply = self.tool(name, "commit", &args)?;
            if field(&reply, "is_error") == true || (reply.is_null() && name == "fina_ledger_post")
            {
                // The v1 ledger stub models a closed accounting period.
                let code =
                    field(&reply, "code")
                        .as_str()
                        .unwrap_or(if name == "fina_ledger_post" {
                            "fina.validation.period_closed"
                        } else {
                            "agentools.tool.failed"
                        });
                self.event("action_failed", json!({"reason":code}))?;
                return self.error("failed", code);
            }
            self.event("effect_confirmed", json!({}))?;
            if approvals.next().is_some() {
                self.event("action_completed", json!({}))?;
                return self.error(
                    "completed",
                    "agentools.precondition.confirmation_token_spent",
                );
            }
        }
        self.call()?;
        self.event("action_completed", json!({}))?;
        self.finish("completed")
    }
}

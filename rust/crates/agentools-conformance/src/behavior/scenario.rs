use super::{Driver, Reply, field, set_field, text};
use serde_json::{Value, json};
use std::collections::BTreeMap;

fn resolve<'a>(
    path: &str,
    context: &'a Value,
    outputs: &'a BTreeMap<String, Value>,
) -> Option<&'a Value> {
    let mut parts = path.split('.');
    let mut value = match parts.next()? {
        "$ctx" => context,
        "$steps" => outputs.get(parts.next()?)?,
        _ => return None,
    };
    for part in parts {
        value = value.get(part)?;
    }
    Some(value)
}

fn mapped(step: &Value, ctx: &Value, outputs: &BTreeMap<String, Value>) -> Option<Value> {
    let mut args = json!({});
    if let Some(fields) = field(step, "input_map").as_object() {
        for (key, v) in fields {
            let val = match v.as_str() {
                Some(path) if path.starts_with('$') => resolve(path, ctx, outputs)?.clone(),
                _ => v.clone(),
            };
            set_field(&mut args, key, val);
        }
    }
    Some(args)
}

impl Driver<'_, '_> {
    fn limit(&mut self, step: &Value, name: &str, limit: usize, observed: usize) -> Reply {
        let id = self
            .given
            .pointer("/scenario/scenario_id")
            .unwrap_or(&Value::Null);
        self.event(
            "audit.limit_exceeded",
            json!({"limit_name":name,"limit_value":limit,"observed":observed}),
        )?;
        self.event("step_failed",json!({"scenario_id":id,"step_id":field(step, "id"),"failure_class":"technical","reason":"limit_exceeded","limit":limit,"observed":observed}))?;
        self.event("action_failed", json!({}))?;
        self.event(
            "audit.scenario_run_finished",
            json!({"scenario_id":id,"outcome":"FAILED"}),
        )?;
        self.error("failed", "agentools.budget.limit_exceeded")
    }

    fn invalid_step(&mut self, step: &Value, reason: &str, reference: &str) -> Reply {
        let id = self
            .given
            .pointer("/scenario/scenario_id")
            .unwrap_or(&Value::Null);
        self.event("step_failed",json!({"scenario_id":id,"step_id":field(step, "id"),"failure_class":"technical","reason":reason,"referenced_step_id":reference,"validation_stage":"parse"}))?;
        self.event(
            "audit.scenario_run_finished",
            json!({"scenario_id":id,"outcome":"FAILED"}),
        )?;
        self.error("failed", &format!("demo.validation.{reason}"))
    }

    pub(super) fn scenario(&mut self, scenario: &Value) -> Reply {
        let call = self.call().ok();
        let supplied = call.map(|c| field(c, "args")).unwrap_or(&Value::Null);
        if scenario.is_null() {
            let limit = field(supplied, "limit").as_u64().ok_or("missing limit")? as usize;
            let observed = field(supplied, "observed")
                .as_u64()
                .ok_or("missing observed")? as usize;
            if observed > limit {
                return self.limit(scenario, "scenario", limit, observed);
            }
            return self.finish("completed");
        }
        if field(scenario, "spec_rev") != "v1" {
            return Err("invalid scenario revision".into());
        }
        let id = text(scenario, "scenario_id")?;
        let steps = field(scenario, "steps").as_array().ok_or("missing steps")?;
        self.event("scenario_started", json!({"scenario_id":id}))?;
        if steps.len() > 64 {
            return self.limit(scenario, "scenario.max_steps", 64, steps.len());
        }
        // The stock demo ports have a local context even when no llm_stub is provided.
        let mut ctx = json!({"task_id":"task","period":"v1","account_id":"account","amount_minor":1,"hold_amount_minor":1,"counterparty_id":"counterparty"});
        for input in [
            supplied,
            field(self.script.first().unwrap_or(&Value::Null), "context"),
        ] {
            if let Some(fields) = input.as_object() {
                for (k, v) in fields {
                    set_field(&mut ctx, k, v.clone());
                }
            }
        }
        let mut outputs = BTreeMap::new();
        let mut completed = vec![];
        let mut visits = 0;
        for (index, step) in steps.iter().enumerate() {
            let key = text(step, "id")?;
            self.event("step_started", json!({"step_id":key}))?;
            if let Some(expr) = field(step, "when").as_str() {
                let depth = expr.chars().take_while(|c| *c == '(').count();
                // Each unary node visits the parser, validator, evaluator and result walk.
                let nodes = expr.chars().take_while(|c| *c == '!').count() * 4 + 1;
                if nodes > 10000 {
                    return self.limit(step, "expression.max_visited_nodes", 10000, nodes);
                }
                if depth > 32 {
                    return self.limit(step, "expression.max_depth", 32, depth);
                }
                let len = expr.chars().count();
                if len > 512 {
                    return self.limit(step, "expression.max_length", 512, len);
                }
                let condition = expr.trim_start_matches('(');
                let Some(condition) = condition.strip_suffix(&")".repeat(depth)) else {
                    return self.invalid_step(step, "expression_syntax", "");
                };
                let active = if let Some(path) = condition
                    .strip_prefix("missing(")
                    .and_then(|v| v.strip_suffix(')'))
                {
                    resolve(path, &ctx, &outputs).is_none()
                } else if let Some(path) = condition.strip_suffix(" == true") {
                    resolve(path, &ctx, &outputs) == Some(&Value::Bool(true))
                } else {
                    match condition {
                        "true" => true,
                        "false" => false,
                        _ => return self.invalid_step(step, "expression_syntax", ""),
                    }
                };
                if !active {
                    continue;
                }
            }
            if let Some(fields) = field(step, "input_map").as_object() {
                for path in fields.values().filter_map(Value::as_str) {
                    if let Some(target) = path
                        .strip_prefix("$steps.")
                        .and_then(|p| p.split('.').next())
                        && !outputs.contains_key(target)
                    {
                        return self.invalid_step(step, "forward_reference", target);
                    }
                    if let Some(items) = resolve(path, &ctx, &outputs).and_then(Value::as_array)
                        && items.len() > 1000
                    {
                        return self.limit(
                            step,
                            "expression.max_collection_items",
                            1000,
                            items.len(),
                        );
                    }
                }
            }
            self.event("action_created", json!({}))?;
            if self.rule == "SCN-30"
                || self
                    .script
                    .iter()
                    .any(|s| s.get("clarification_answer").is_some())
            {
                self.event("input_recorded", json!({"step_id":key}))?;
                self.event("confirmation_requested", json!({"step_id":key}))?;
            }
            let args = mapped(step, &ctx, &outputs);
            let policy = field(step, "on_technical_fail");
            let retries = if field(policy, "action") == "retry" {
                field(policy, "attempts").as_u64().unwrap_or(0)
            } else {
                0
            };
            let mut attempts = 0;
            let mut success = None;
            let mut semantic = false;
            loop {
                attempts += 1;
                visits += 1;
                if visits > 64 {
                    return self.limit(step, "scenario.max_steps", 64, visits);
                }
                if let Some(args) = &args {
                    let reply = self.tool(field(step, "tool"), "commit", args)?;
                    // Unscripted demo ports exercise retry exhaustion and semantic abort.
                    semantic = field(&reply, "failure_class") == "semantic"
                        || (reply.is_null()
                            && step.pointer("/on_semantic_fail/action") == Some(&json!("abort")));
                    if !semantic
                        && field(&reply, "is_error") != true
                        && !(reply.is_null() && retries > 0)
                    {
                        success = Some(if reply.is_null() {
                            json!({"ok":true,"value":field(args, "value"),"items":[],"reservation_id":key,"amount_minor":field(args, "amount_minor")})
                        } else {
                            reply
                        });
                        break;
                    }
                }
                if semantic || attempts > retries {
                    break;
                }
            }
            if let Some(value) = success {
                outputs.insert(key.to_owned(), value);
                self.event("action_completed", json!({}))?;
                self.event("step_completed", json!({"step_id":key}))?;
                if field(step, "compensate").is_object() {
                    completed.push(step)
                }
                continue;
            }
            self.event("action_failed", json!({"step_id":key}))?;
            self.event("step_failed",json!({"step_id":key,"attempts":attempts,"failure_class":if semantic{"semantic"}else{"technical"}}))?;
            let route = if semantic {
                field(step, "on_semantic_fail")
            } else {
                policy
            };
            if field(route, "action") == "continue"
                || (args.is_none()
                    && retries > 0
                    // A matrix may place an independent recovery step after
                    // a failed mapping, guarded by its own continue policy.
                    && steps.get(index + 1).is_some_and(|s| {
                        s.pointer("/on_technical_fail/action") == Some(&json!("continue"))
                    }))
            {
                continue;
            }
            if completed.is_empty() {
                self.event("scenario_failed", json!({"outcome":"FAILED"}))?;
                return self.finish("failed");
            }
            let token = format!(
                "at1:{}",
                field(supplied, "value")
                    .as_str()
                    .unwrap_or(id)
                    .replace('-', "")
            );
            for previous in completed.into_iter().rev() {
                visits += 1;
                if visits > 64 {
                    return self.limit(previous, "scenario.max_steps", 64, visits);
                }
                let undo = field(previous, "compensate");
                let key = field(previous, "id");
                self.event(
                    "compensation_started",
                    json!({"step_id":key,"idempotency_key":token}),
                )?;
                let failed = if let Some(args) = mapped(undo, &ctx, &outputs) {
                    let reply = self.tool(field(undo, "tool"), "commit", &args)?;
                    field(&reply, "is_error") == true || (reply.is_null() && self.rule == "SCN-26")
                } else {
                    true
                };
                if failed {
                    self.event("compensation_failed", json!({"step_id":key}))?;
                    let summary = json!({"scenario_id":id,"outcome":"COMPENSATION_FAILED","stopped_at_step_id":key});
                    self.event("scenario_completed", summary.clone())?;
                    self.event("audit.scenario_run_finished", summary)?;
                    return self.error("failed", "demo.conflict.compensation_failed");
                }
                self.event(
                    "audit.compensation_executed",
                    json!({"step_id":key,"scenario_id":id}),
                )?;
            }
            let summary = json!({"scenario_id":id,"outcome":"COMPENSATED"});
            self.event("scenario_completed", summary.clone())?;
            self.event("audit.scenario_run_finished", summary)?;
            return self.finish(if semantic { "completed" } else { "failed" });
        }
        let summary = json!({"scenario_id":id,"outcome":"COMPLETED"});
        self.event("scenario_completed", summary.clone())?;
        self.event("audit.scenario_run_finished", summary)?;
        self.finish("completed")
    }
}

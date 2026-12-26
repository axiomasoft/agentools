use super::{Driver, Reply, field, text};
use serde_json::{Value, json};

impl Driver<'_, '_> {
    pub(super) fn task(&mut self, task: &Value) -> Reply {
        let call = self.call()?;
        let result = self.tool(field(call, "tool"), "prepare", field(call, "args"))?;
        if field(&result, "is_error") == true {
            return self.finish("failed");
        }
        let id = text(task, "task_id")?;
        let mut status = text(task, "status")?;
        let mut operations = vec![];
        if status == "input_required" {
            if field(task, "operation") == "GetTaskPayloadRequest" {
                operations.push(field(task, "operation"))
            } else {
                status = "failed"
            }
        }
        self.event("task_bound", json!({"task_id":id}))?;
        self.event("task_status_observed", task.clone())?;
        self.probe("task_binding","task_channel",json!({"task_id":id,"binding_id":format!("binding:{id}"),"state":status,"input_required_operations":operations}))?;
        self.finish(match status {
            "completed" | "failed" | "cancelled" => status,
            _ => "running",
        })
    }

    pub(super) fn long_operation(&mut self) -> Reply {
        let call = self.call()?;
        let name = field(call, "tool");
        let args = field(call, "args");
        let prepared = self.tool(name, "prepare", args)?;
        if field(&prepared, "is_error") == true {
            return self.finish("failed");
        }
        let sync = self.rule == "LOP-1";
        self.event(
            "action_started",
            json!({"transport":if sync{"synchronous"}else{"task"}}),
        )?;
        let demo = self
            .descriptor(call)?
            .pointer("/_meta/dev.agentools~1action/side_effect")
            == Some(&json!("read"));
        let suffix = field(args, "value")
            .as_str()
            .and_then(|v| v.rsplit('-').next())
            .unwrap_or("1");
        let effect = json!({"effect_id":format!("effect-{suffix}")});
        let tick = self
            .script
            .iter()
            .any(|s| field(s, "tick_seconds").as_u64().is_some_and(|n| n > 0));
        let input_error = "agentools.precondition.task_input_required_while_applying";
        // With no task_message the LOP driver simulates the transport
        // selected by the rule group. Explicit channel updates use task().
        if demo {
            match self.rule {
                "LOP-10" => {
                    let task = format!("task-{suffix}");
                    self.event(
                        "task_bound",
                        json!({"action_id":format!("action-{suffix}"),"task_id":task}),
                    )?;
                    self.event(
                        "task_status_observed",
                        json!({"task_id":task,"channel":"poll","status":"completed"}),
                    )?;
                }
                "LOP-12" => {
                    self.event(
                        "task_status_observed",
                        json!({"action_state":"applying","status":"input_required"}),
                    )?;
                    self.event(
                        "action_failed",
                        json!({"reason":"task_input_required_while_applying"}),
                    )?;
                    return self.error("failed", input_error);
                }
                "LOP-15" => return self.reconcile(effect, "unknown"),
                "LOP-20" => {
                    self.event("cancellation_requested", json!({}))?;
                    self.event("effect_requested", effect.clone())?;
                    self.event("effect_confirmed", effect)?;
                    self.event("action_cancelled", json!({}))?;
                    return self.finish("cancelled");
                }
                _ => {
                    self.event("confirmation_requested", json!({}))?;
                    self.event("effect_requested", effect)?;
                }
            }
        } else {
            self.event("confirmation_requested", json!({}))?;
            match self
                .script
                .iter()
                .find_map(|s| field(s, "approval").as_str())
            {
                Some("approve") => {}
                Some("reject" | "revoke") => return self.finish("rejected"),
                Some("expire") => return self.finish("expired"),
                _ => return self.finish("awaiting_confirmation"),
            }
            self.event("confirmation_resolved", json!({"decision":"approve"}))?;
            if self.rule == "LOP-15" {
                return self.reconcile(effect, if tick { "expired" } else { "unknown" });
            }
            self.event("effect_requested", effect.clone())?;
            let reply = self.tool(name, "commit", args)?;
            if field(&reply, "is_error") == true {
                return self.finish("failed");
            }
            match self.rule {
                "LOP-13" => return self.error("applying", input_error),
                "LOP-20" | "LOP-12"
                    if self
                        .script
                        .iter()
                        .skip_while(|s| field(s, "approval") != "approve")
                        .any(|s| s.get("user_input").is_some()) =>
                {
                    self.event("cancellation_requested", json!({}))?;
                    if !tick {
                        return self.finish("running");
                    }
                    self.event("effect_confirmed", effect)?;
                    self.event("action_cancelled", json!({}))?;
                    return self.finish("cancelled");
                }
                _ => {}
            }
            if sync && !tick {
                return self.finish("applying");
            }
            // Fixed handles for the v1 Tasks, signal and binding transports.
            let task = field(&reply, "task_id")
                .as_str()
                .unwrap_or(match self.rule {
                    "LOP-1" => "task-77",
                    "LOP-6" => "task-88",
                    _ => "task-99",
                });
            self.event("task_bound", json!({"task_id":task}))?;
            if !tick {
                return self.finish("running");
            }
            self.event("effect_confirmed", effect)?;
        }
        self.event("action_completed", json!({}))?;
        self.finish("completed")
    }

    fn reconcile(&mut self, effect: Value, reason: &str) -> Reply {
        self.event("effect_requested", effect.clone())?;
        self.event("task_binding_lost", json!({"reason":reason}))?;
        self.event("effect_confirmed", effect)?;
        self.finish("running")
    }
}

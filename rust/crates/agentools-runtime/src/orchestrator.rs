//! Single-model local turns. Trusted read tools enrich the frozen context.
use crate::{Result, history_port::HistoryPort, model_port::*};
use agentools_core::{
    bot_spec::{BotSpec, CompiledBotSpec},
    decider::*,
    hash::hash_v1,
    ids::*,
};
use agentools_store_sqlite as store;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde_json::{Value, json};
use std::collections::BTreeMap;

/// Host-owned, deterministic read functions.
pub type ReadTools = BTreeMap<String, fn(&str) -> Value>;

/// Bind all ports before touching a conversation.
pub struct BotCompiler;
impl BotCompiler {
    /// This local runtime has no guard, remote history or media executor.
    pub fn compile<M: ModelPort, H: HistoryPort>(
        spec: BotSpec,
        tools: ReadTools,
        mut models: BTreeMap<String, M>,
        history: Option<H>,
    ) -> Result<Bot<M, H>> {
        spec.validate()?;
        if spec.history != "local" || spec.voice_plugin.is_some() || !spec.guards.is_empty() {
            return Err("missing host port".into());
        }
        if spec.tools.iter().any(|name| !tools.contains_key(name)) {
            return Err("missing tool".into());
        }
        if spec.tools.len() > spec.limits.tool_calls as usize
            || spec.tools.len() >= spec.limits.max_steps as usize
            || spec.limits.reserved_output_tokens >= spec.limits.max_context_tokens
        {
            return Err("limits".into());
        }
        let model = models.remove(&spec.model).ok_or("missing model")?;
        if model.is_scripted() != (spec.model == "demo.fixed") {
            return Err("invalid scripted binding".into());
        }
        Ok(Bot {
            spec: spec.compile()?,
            tools,
            model,
            history: history.ok_or("missing history")?,
        })
    }
}

/// Validated local host.
pub struct Bot<M, H> {
    spec: CompiledBotSpec,
    tools: ReadTools,
    model: M,
    history: H,
}

/// Return a published reply without acquiring a lease.
pub fn inspect(db: &Connection, conversation: &str, key: &str) -> Result<Option<Value>> {
    let body: Option<String> = db
        .query_row(
            "SELECT m.body_ref FROM agt_turns t
         JOIN agt_messages m ON m.id=t.published_ref
         WHERE t.conversation_key=?1 AND t.trigger_key=?2 AND t.state='completed'",
            [conversation, key],
            |r| r.get(0),
        )
        .optional()?;
    Ok(body.map(|s| serde_json::from_str(&s)).transpose()?)
}

fn cached(db: &Connection, id: &str) -> Result<Option<String>> {
    let prior: Option<(String, Option<String>)> = db
        .query_row(
            "SELECT state,response_ref FROM agt_attempts WHERE id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    match prior {
        None => Ok(None),
        Some((state, Some(value))) if state == "succeeded" => Ok(Some(value)),
        _ => Err("attempt already consumed".into()),
    }
}

impl<M: ModelPort, H: HistoryPort> Bot<M, H> {
    /// Admit or replay the trigger, keeping the original body and policy immutable.
    pub async fn run(
        &self,
        db: &mut Connection,
        conversation: &str,
        key: &str,
        body: &str,
    ) -> Result<Value> {
        let spec = self.spec.spec();
        let policy_hash = hash_v1("local", "bot.policy", &json!(spec))?;
        let turn_id = TurnId(hash_v1(
            "local",
            "bot.turn",
            &json!([spec.bot, conversation, key]),
        )?);
        let delivery = derive_delivery_id(&turn_id);
        let revision = spec.revision as i64;
        let existing: Option<(String, i64)> = db
            .query_row(
                "SELECT bot_id,bot_revision FROM agt_conversations WHERE id=?1",
                [conversation],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        if let Some((bot, rev)) = existing {
            if bot != spec.bot || rev != revision {
                return Err(store::Error::Conflict.into());
            }
        } else {
            store::create_conversation(
                db,
                conversation,
                "local",
                &spec.bot,
                revision,
                &policy_hash,
            )?;
        }
        let id = store::admit_turn_local(
            db,
            conversation,
            key,
            body,
            &policy_hash,
            &turn_id.0,
            &delivery.0,
        )?;
        if let Some(reply) = inspect(db, conversation, key)? {
            return Ok(reply);
        }
        let (now, until, cursor): (String, String, i64) = db.query_row(
            "SELECT datetime('now'),datetime('now',?2),history_cursor FROM agt_turns WHERE id=?1",
            params![
                id,
                format!("+{} seconds", spec.limits.max_wall_ms / 1000 + 10)
            ],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )?;
        let mut turn = store::acquire_lease(db, &id, &now, &until)?;
        let mut messages = self.history.messages(db, &id)?;
        for (i, name) in spec.tools.iter().enumerate() {
            let tool_id = derive_attempt_id(&turn_id, i as u32, 0);
            let content = if let Some(value) = cached(db, &tool_id.0)? {
                serde_json::from_str(&value)?
            } else {
                let hash = hash_v1("local", "tool.read", &json!([name, body]))?;
                turn = store::fence_attempt(
                    db,
                    turn,
                    &store::Attempt {
                        id: &tool_id.0,
                        step: i as i64 + 1,
                        attempt_no: 1,
                        kind: "tool",
                        idem_class: "read_only",
                        idem_key: &tool_id.0,
                        request_hash: &hash,
                    },
                )?;
                let value = self.tools.get(name).ok_or("unknown_tool")?(body);
                turn = store::settle_attempt(
                    db,
                    turn,
                    &tool_id.0,
                    "succeeded",
                    Some(&value.to_string()),
                    None,
                )?;
                value
            };
            messages.push(json!({"role":"tool","name":name,"content":content}));
        }
        let step = spec.tools.len() as u32;
        let attempt_id = derive_attempt_id(&turn_id, step, 0);
        let epoch = turn.epoch as u64;
        let policy = PolicySnapshot {
            policy_hash: policy_hash.clone(),
            required_guards: vec![],
            max_steps: spec.limits.max_steps,
            requires_budget: false,
        };
        let state = RunState {
            turn_id,
            phase: RunPhase::Running { step },
            version: turn.version as u64,
            epoch,
            policy_hash,
            history_cursor: cursor.try_into()?,
            budget_reserved: false,
            active_attempt: None,
            guards_passed: vec![],
        };
        let total_ms = u64::from(spec.limits.max_wall_ms);
        let mut request = ModelCallRequest {
            attempt_id: attempt_id.0.clone(),
            content_version: spec.instructions_ref.clone(),
            route: spec.model.clone(),
            data_region: "local".into(),
            messages,
            tools: spec.tools.clone(),
            limits: ModelLimits {
                ttfb_ms: total_ms.min(5000),
                total_ms,
                max_output_tokens: spec.limits.reserved_output_tokens,
                max_cost_minor: 0,
            },
            request_hash: String::new(),
        };
        request.request_hash = hash_v1("local", "model.request", &json!(request))?;
        let dispatch = decide(
            &state,
            &RunEvent::ContextCompiled {
                context_hash: request.request_hash.clone(),
            },
            &policy,
            0,
        )
        .map_err(|e| format!("{:?}", e.code))?;
        if !matches!(&dispatch.intents[..],[Intent::Dispatch{attempt_id:id}] if *id==attempt_id) {
            return Err("dispatch denied".into());
        }
        let response = if let Some(saved) = cached(db, &attempt_id.0)? {
            saved
        } else {
            turn = store::fence_attempt(
                db,
                turn,
                &store::Attempt {
                    id: &attempt_id.0,
                    step: i64::from(step) + 1,
                    attempt_no: 1,
                    kind: "model",
                    idem_class: "read_only",
                    idem_key: &attempt_id.0,
                    request_hash: &request.request_hash,
                },
            )?;
            let outcome = self.model.call(request).await;
            let (status, error) = match &outcome {
                ModelCallOutcome::Completed { .. } => ("succeeded", None),
                ModelCallOutcome::UncertainAfterSend { cause } => ("unknown", Some(cause.as_str())),
                ModelCallOutcome::RefusedBeforeSend { code } => ("failed", Some(code.as_str())),
            };
            if let Some(code) = error {
                let failed =
                    store::settle_attempt(db, turn, &attempt_id.0, status, None, Some(code))?;
                if status == "failed" {
                    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
                    tx.execute(
                        "UPDATE agt_turns SET state='failed',version=version+1,
                         updated_at=CURRENT_TIMESTAMP
                         WHERE id=?1 AND epoch=?2 AND version=?3",
                        params![id, failed.epoch, failed.version],
                    )?;
                    tx.commit()?;
                }
                return Err(format!("{status}: {code}").into());
            }
            let saved =
                json!({"is_scripted":self.model.is_scripted(),"outcome":outcome}).to_string();
            turn = store::settle_attempt(db, turn, &attempt_id.0, status, Some(&saved), None)?;
            saved
        };
        let receipt_hash = hash_v1("local", "model.receipt", &serde_json::from_str(&response)?)?;
        let decision = decide(
            &dispatch.next_state,
            &RunEvent::EffectSettled {
                attempt_id,
                epoch,
                outcome: AttemptOutcome::Succeeded { receipt_hash },
            },
            &policy,
            0,
        )
        .map_err(|e| format!("{:?}", e.code))?;
        let Some(AttemptState::Fenced {
            attempt_id,
            request_hash,
            kind: AttemptKind::Publish,
            idem_key,
            ..
        }) = decision.next_state.active_attempt
        else {
            return Err("publication denied".into());
        };
        // Local publication is atomic. An expired publish fence without a message
        // can be reclaimed because no external delivery could have escaped.
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let reclaimed = tx.execute(
            "UPDATE agt_attempts SET state='fenced',epoch=?2
             WHERE id=?1 AND state='unknown' AND kind='publish'
               AND request_hash=?3 AND turn_id=?4
               AND EXISTS(SELECT 1 FROM agt_turns
                          WHERE id=?4 AND epoch=?2 AND version=?5
                            AND state='publishing' AND published_ref IS NULL)",
            params![attempt_id.0, turn.epoch, request_hash, id, turn.version],
        )?;
        tx.commit()?;
        if reclaimed == 0 {
            turn = store::fence_attempt(
                db,
                turn,
                &store::Attempt {
                    id: &attempt_id.0,
                    step: i64::from(step) + 2,
                    attempt_no: 1,
                    kind: "publish",
                    idem_class: "keyed",
                    idem_key: &idem_key,
                    request_hash: &request_hash,
                },
            )?;
        }
        store::publish_local_atomic(db, turn, &attempt_id.0, &delivery.0, &response)?;
        Ok(serde_json::from_str(&response)?)
    }
}

//! Single-model local turns. Trusted read tools enrich the frozen context.
use crate::{Result, RuntimeError, history_port::HistoryPort, model_port::*};
use agentools_core::{
    bot_spec::{BotSpec, CompiledBotSpec},
    decider::*,
    hash::hash_v1,
    ids::*,
};
use agentools_store_sqlite::{Attempt, SqliteBotStore, Turn};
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
            return Err(RuntimeError::InvalidConfig("missing host port"));
        }
        if spec.tools.iter().any(|name| !tools.contains_key(name)) {
            return Err(RuntimeError::InvalidConfig("missing tool"));
        }
        if spec.tools.len() > spec.limits.tool_calls as usize
            || spec.tools.len() >= spec.limits.max_steps as usize
            || spec.limits.reserved_output_tokens >= spec.limits.max_context_tokens
        {
            return Err(RuntimeError::InvalidConfig("limits"));
        }
        let model = models
            .remove(&spec.model)
            .ok_or(RuntimeError::InvalidConfig("missing model"))?;
        if model.is_scripted() != (spec.model == "demo.fixed") {
            return Err(RuntimeError::InvalidConfig("invalid scripted binding"));
        }
        Ok(Bot {
            spec: spec.compile()?,
            tools,
            model,
            history: history.ok_or(RuntimeError::InvalidConfig("missing history"))?,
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
pub fn inspect(store: &SqliteBotStore, conversation: &str, key: &str) -> Result<Option<Value>> {
    let body = store.inspect_published(conversation, key)?;
    Ok(body.map(|s| serde_json::from_str(&s)).transpose()?)
}

fn cached(store: &SqliteBotStore, id: &str) -> Result<Option<String>> {
    match store.cached_attempt(id)? {
        None => Ok(None),
        Some((state, Some(value))) if state == "succeeded" => Ok(Some(value)),
        _ => Err(RuntimeError::InvalidConfig("attempt already consumed")),
    }
}

impl<M: ModelPort, H: HistoryPort> Bot<M, H> {
    /// Admit or replay the trigger, keeping the original body and policy immutable.
    pub async fn run(
        &self,
        store: &mut SqliteBotStore,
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
        let revision = i64::try_from(spec.revision)?;

        store.ensure_conversation(conversation, "local", &spec.bot, revision, &policy_hash)?;
        let id = store.admit_turn(
            conversation,
            key,
            body,
            &policy_hash,
            &turn_id.0,
            &delivery.0,
        )?;
        if let Some(reply) = inspect(store, conversation, key)? {
            return Ok(reply);
        }

        let lease_seconds = u64::from(spec.limits.max_wall_ms / 1000 + 10);
        let (now, until, cursor) = store.lease_window_and_cursor(&id, lease_seconds)?;
        let mut turn = store.acquire_lease(&id, &now, &until)?;
        let mut messages = self.history.messages(store, &id)?;

        turn = self.run_read_tools(store, turn, &turn_id, body, &mut messages)?;

        let step = u32::try_from(spec.tools.len())?;
        let attempt_id = derive_attempt_id(&turn_id, step, 0);
        let epoch = u64::try_from(turn.epoch)?;
        let policy = PolicySnapshot {
            policy_hash: policy_hash.clone(),
            required_guards: vec![],
            max_steps: spec.limits.max_steps,
            requires_budget: false,
        };
        let state = RunState {
            turn_id: turn_id.clone(),
            phase: RunPhase::Running { step },
            version: u64::try_from(turn.version)?,
            epoch,
            policy_hash,
            history_cursor: u64::try_from(cursor)?,
            budget_reserved: false,
            active_attempt: None,
            guards_passed: vec![],
        };

        let (next_turn, response, dispatch) = self
            .run_model_step(store, turn, &state, &policy, &attempt_id, messages, step)
            .await?;
        turn = next_turn;

        self.publish_reply(
            store,
            turn,
            &dispatch,
            &policy,
            &attempt_id,
            epoch,
            step,
            &delivery,
            &response,
        )
    }

    fn run_read_tools<'a>(
        &self,
        store: &mut SqliteBotStore,
        mut turn: Turn<'a>,
        turn_id: &TurnId,
        body: &str,
        messages: &mut Vec<Value>,
    ) -> Result<Turn<'a>> {
        for (i, name) in self.spec.spec().tools.iter().enumerate() {
            let tool_step = u32::try_from(i)?;
            let tool_id = derive_attempt_id(turn_id, tool_step, 0);
            let content = if let Some(value) = cached(store, &tool_id.0)? {
                serde_json::from_str(&value)?
            } else {
                let hash = hash_v1("local", "tool.read", &json!([name, body]))?;
                turn = store.fence_attempt(
                    turn,
                    &Attempt {
                        id: &tool_id.0,
                        step: i64::from(tool_step) + 1,
                        attempt_no: 1,
                        kind: "tool",
                        idem_class: "read_only",
                        idem_key: &tool_id.0,
                        request_hash: &hash,
                    },
                )?;
                let value = self.tools.call(name, body)?;
                turn = store.settle_attempt_with_usage(
                    turn,
                    &tool_id.0,
                    "succeeded",
                    Some(&value.to_string()),
                    None,
                    None,
                    false,
                )?;
                value
            };
            messages.push(json!({"role": "tool", "name": name, "content": content}));
        }
        Ok(turn)
    }

    #[allow(clippy::too_many_arguments)]
    async fn run_model_step<'a>(
        &self,
        store: &mut SqliteBotStore,
        mut turn: Turn<'a>,
        state: &RunState,
        policy: &PolicySnapshot,
        attempt_id: &AttemptId,
        messages: Vec<Value>,
        step: u32,
    ) -> Result<(Turn<'a>, String, Decision)> {
        let spec = self.spec.spec();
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
            state,
            &RunEvent::ContextCompiled {
                context_hash: request.request_hash.clone(),
            },
            policy,
            0,
        )?;
        let matches_dispatch = matches!(
            dispatch.intents.as_slice(),
            [Intent::Dispatch { attempt_id: id }] if id == attempt_id
        );
        if !matches_dispatch {
            return Err(RuntimeError::InvalidConfig("dispatch denied"));
        }

        let response = if let Some(saved) = cached(store, &attempt_id.0)? {
            saved
        } else {
            turn = store.fence_attempt(
                turn,
                &Attempt {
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
            let (status, error, usage_json) = match &outcome {
                ModelCallOutcome::Completed { usage, .. } => {
                    let usage_str = match usage {
                        Usage::Known(stats) => Some(serde_json::to_string(stats)?),
                        Usage::Unknown => None,
                    };
                    ("succeeded", None, usage_str)
                }
                ModelCallOutcome::UncertainAfterSend { cause } => {
                    ("unknown", Some(cause.as_str()), None)
                }
                ModelCallOutcome::RefusedBeforeSend { code } => {
                    ("failed", Some(code.as_str()), None)
                }
            };
            if let Some(code) = error {
                let fail_turn = status == "failed";
                store.settle_attempt_with_usage(
                    turn,
                    &attempt_id.0,
                    status,
                    None,
                    Some(code),
                    None,
                    fail_turn,
                )?;
                return Err(RuntimeError::Execution(format!("{status}: {code}")));
            }
            let saved =
                json!({"is_scripted": self.model.is_scripted(), "outcome": outcome}).to_string();
            turn = store.settle_attempt_with_usage(
                turn,
                &attempt_id.0,
                status,
                Some(&saved),
                None,
                usage_json.as_deref(),
                false,
            )?;
            saved
        };
        Ok((turn, response, dispatch))
    }

    #[allow(clippy::too_many_arguments)]
    fn publish_reply(
        &self,
        store: &mut SqliteBotStore,
        mut turn: Turn<'_>,
        dispatch: &Decision,
        policy: &PolicySnapshot,
        attempt_id: &AttemptId,
        epoch: u64,
        step: u32,
        delivery: &DeliveryId,
        response: &str,
    ) -> Result<Value> {
        let receipt_hash = hash_v1("local", "model.receipt", &serde_json::from_str(response)?)?;
        let decision = decide(
            &dispatch.next_state,
            &RunEvent::EffectSettled {
                attempt_id: attempt_id.clone(),
                epoch,
                outcome: AttemptOutcome::Succeeded { receipt_hash },
            },
            policy,
            0,
        )?;
        let Some(AttemptState::Fenced {
            attempt_id: publish_id,
            request_hash,
            kind: AttemptKind::Publish,
            idem_key,
            ..
        }) = decision.next_state.active_attempt
        else {
            return Err(RuntimeError::InvalidConfig("publication denied"));
        };
        // Local publication is atomic. An expired publish fence without a message
        // can be reclaimed because no external delivery could have escaped.
        if !store.reclaim_publish_fence(turn, &publish_id.0, &request_hash)? {
            turn = store.fence_attempt(
                turn,
                &Attempt {
                    id: &publish_id.0,
                    step: i64::from(step) + 2,
                    attempt_no: 1,
                    kind: "publish",
                    idem_class: "keyed",
                    idem_key: &idem_key,
                    request_hash: &request_hash,
                },
            )?;
        }
        store.publish_local_atomic(turn, &publish_id.0, &delivery.0, response)?;
        Ok(serde_json::from_str(response)?)
    }
}

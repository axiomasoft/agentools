//! Pure run decisions. An outbound intent is executed only after committing its fence.
mod error;
mod recovery;
mod transition;
mod types;

pub use error::{DecisionError, DecisionErrorCode};
pub use recovery::{Recovery, fence_retry};
pub use transition::{decide, decide_with_recovery};
pub use types::{
    AttemptKind, AttemptOutcome, AttemptState, Decision, IdempotencyClass, Intent, PolicySnapshot,
    ReconcileOutcome, RunEvent, RunPhase, RunState, SuspendReason, TerminalOutcome,
};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::*;
    use crate::jcs;
    use AttemptState::*;
    use DecisionErrorCode::*;
    use RunEvent::*;
    use RunPhase::*;

    fn setup() -> (RunState, PolicySnapshot) {
        (
            RunState {
                turn_id: TurnId("turn".into()),
                phase: Running { step: 1 },
                version: 3,
                epoch: 1,
                policy_hash: "p".into(),
                history_cursor: 0,
                budget_reserved: false,
                active_attempt: None,
                guards_passed: vec![],
            },
            PolicySnapshot {
                policy_hash: "p".into(),
                required_guards: vec!["policy".into(), "billing".into()],
                max_steps: 4,
                requires_budget: false,
            },
        )
    }

    #[test]
    fn lease_loss_matrix() -> Result<(), DecisionError> {
        use IdempotencyClass::*;
        let (mut s, p) = setup();
        for class in [ReadOnly, Keyed, NonIdempotent] {
            let id = AttemptId("old".into());
            s.active_attempt = Some(Fenced {
                attempt_id: id.clone(),
                epoch: 1,
                kind: AttemptKind::Tool,
                idem_class: class,
                idem_key: "key".into(),
                request_hash: "hash".into(),
            });
            let event = LeaseAcquired { epoch: 2 };
            let d = decide(&s, &event, &p, 0)?;
            assert_eq!(
                d.next_state.active_attempt,
                Some(Unknown {
                    attempt_id: id.clone(),
                    cause: "LeaseLost".into()
                })
            );
            assert_eq!(
                decide(&d.next_state, &LeaseAcquired { epoch: 1 }, &p, 0),
                Err(d.next_state.error(StaleEpoch))
            );
            match class {
                ReadOnly => assert_eq!(
                    d.intents,
                    vec![Intent::Dispatch {
                        attempt_id: AttemptId("att_7c501a2d5b7c41dee2efd25a29".into())
                    }]
                ),
                Keyed => assert_eq!(d.intents, vec![Intent::Dispatch { attempt_id: id }]),
                NonIdempotent => {
                    assert!(d.intents.is_empty());
                    assert_eq!(
                        d.next_state.phase,
                        Suspended(SuspendReason::Reconciliation {
                            attempt_id: id.clone()
                        })
                    );
                    assert_eq!(
                        decide_with_recovery(
                            &s,
                            &event,
                            &p,
                            0,
                            Recovery {
                                queryable: true,
                                ..Recovery::default()
                            }
                        )?
                        .intents,
                        vec![Intent::Query { attempt_id: id }]
                    )
                }
            }
        }
        Ok(())
    }

    #[test]
    fn paid_recovery_requires_new_budget() -> Result<(), DecisionError> {
        let (mut s, mut p) = setup();
        p.requires_budget = true;
        s.budget_reserved = true;
        let old = decide(
            &s,
            &ContextCompiled {
                context_hash: "body".into(),
            },
            &p,
            0,
        )?
        .next_state;
        let original = old
            .active_attempt
            .as_ref()
            .ok_or_else(|| s.error(ActiveAttemptConflict))?;
        let lost = decide(&old, &LeaseAcquired { epoch: 2 }, &p, 0)?;
        assert_eq!(lost.intents, vec![Intent::ReserveBudget]);
        assert_eq!(
            fence_retry(&lost.next_state, original, &p, 0),
            Err(s.error(BudgetNotReserved))
        );
        let paid = decide(
            &lost.next_state,
            &BudgetReserved {
                reservation_ref: "r".into(),
            },
            &p,
            0,
        )?;
        let retry = fence_retry(&paid.next_state, original, &p, 0)?;
        let id = derive_attempt_id(&s.turn_id, 1, 1);
        assert_eq!(
            retry.intents,
            vec![Intent::Dispatch {
                attempt_id: id.clone()
            }]
        );
        assert!(
            matches!(&retry.next_state.active_attempt, Some(Fenced { epoch: 2, request_hash, .. }) if request_hash == "body")
        );
        let settled = EffectSettled {
            attempt_id: id,
            epoch: 2,
            outcome: AttemptOutcome::Succeeded {
                receipt_hash: "result".into(),
            },
        };
        assert!(decide(&retry.next_state, &settled, &p, 0).is_ok());
        Ok(())
    }

    #[test]
    fn guards_and_replay() -> Result<(), DecisionError> {
        let (s, p) = setup();
        let guard = |name: &str| GuardEvaluated {
            guard: name.into(),
            passed: true,
            reason: None,
        };
        let first = decide(&s, &guard("policy"), &p, 0)?;
        assert!(first.intents.is_empty());
        assert_eq!(first, decide(&s, &guard("policy"), &p, 0)?);
        assert_eq!(
            jcs::canonicalize(&serde_json::json!(first.next_state)),
            Ok(
                r#"{"active_attempt":null,"budget_reserved":false,"epoch":1,"guards_passed":["policy"],"history_cursor":0,"phase":{"phase":"running","step":1},"policy_hash":"p","turn_id":"turn","version":4}"#
                    .into()
            )
        );
        let last = decide(&first.next_state, &guard("billing"), &p, 0)?;
        assert_eq!(
            last.intents,
            vec![Intent::Publish {
                delivery_id: DeliveryId("dlv_ee582a50016dbafb64393fd70a".into()),
                content_ref: "turn".into()
            }]
        );
        assert!(decide(&last.next_state, &guard("billing"), &p, 0).is_err());
        Ok(())
    }

    #[test]
    fn decision_error_implements_display_and_error() {
        let (s, _) = setup();
        let err: Box<dyn std::error::Error> = Box::new(s.error(StaleEpoch));
        assert!(err.to_string().contains("stale_epoch"));
    }
}

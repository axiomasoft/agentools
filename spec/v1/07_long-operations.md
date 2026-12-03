# 07 — Long Operations: Two Mandatory Paths, Task Association, Verification, Cooperative Cancellation

> Specification revision: `v1` (contents and status — `README.md`). The basis for the wire protocol is the MCP
> revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> and conformance levels are defined in `00_overview.md`; the lifecycle and transition table are in
> `03_action-lifecycle.md`; the confirmation gate is in `04_confirmation.md`; clarifications and their single
> binding are in `05_clarification-mrtr.md`; and scenarios are in `06_scenarios.md`. Normative keywords are
> defined according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document standardizes a **long-running operation** – an action whose result is not ready when the call
is answered. Here, the focus is not on performance, but on the observability of the outcome: until the
result is recorded, the only thing two implementations can agree on is the action log.

The document's specification relies on three facts, not a preference. First: expanding the counterparty's
tasks is a **optional feature**, so a long operation must be expressible and without it; an implementation
that only handles the path over the task is unusable in an offline-first context where there are no tasks.
Second: the protocol does not enumerate the counterparty's tasks, so the lost task identifier cannot be
recovered – therefore, it is necessary to record it in the log upon the first observation of its status.
Third: cancellation is **cooperative** – the counterparty confirms the intention, but is not obligated to
stop the work, so "cancellation" cannot be the result of a cancellation call and can only be observed from
the log.
RAG: ✅ 2026-07-26 — R-11 §4: Official SDKs do not have a complete implementation of the task extension feature (issue blocked, "needs decision"); support for `notifications/progress` on tasks is not provided; `tasks/list` has been removed due to security-by-design, and the lost task identifier cannot be recovered; "Cancellation is cooperative – the server acknowledges the intent but is not obligated to stop the work."

The default document level is `L2` (`00_overview.md` §4); there are no declared deviations. The schema for
the document is `schema/task-binding.json`; the states and transitions used by the document are defined in
the table in document `03` (`ALC-14`); the document does not declare any of its own states.

---

## 1. Document Boundaries

The document manages two long operation paths, linking the action to the counterparty's task, displaying
task statuses in the log, the verification state, and cooperative cancellation at the action level. It
**does not** standardize: the list of states and the transition table (document `03` is the only source),
the mechanism for recording effects and the executor's epoch (documents `03`, `ALC-24`…`ALC-28`), the gate
before writing (document `04`), the primitive clarification and its binding (document `05`), the original
script execution (document `06`), the codes for standardized errors (document `09`), and the coverage of
both paths with vectors (document `11` and the revision body).

The name of the task extension capability, its methods, and the maturity of its publication are external
facts of the counterparty: the standard specifies the **behavior** of the implementation, whether the
extension is present or absent, rather than the date or name (`00_overview.md` `OVR-4`).

## 2. Two Paths for Long Operations

**LOP-1 (MUST NOT, L2).** Scenario and tool authors MUST NOT make the counterparty's optional tasks
extension a hard dependency. Its absence MUST NOT make a scenario or tool unusable, including in an
offline-first deployment without tasks.

**LOP-2 (MUST, L2).** A conforming implementation MUST support both paths for a long operation: a
counterparty task and a synchronous call without tasks. A level claim requires passing the corpus vectors
for both.

**LOP-3 (MUST, L2).** The synchronous path MUST use the same journal, confirmation gate (document `04`),
effect registry events (`ALC-24`) and observable action states as the task path. Without a task, observe
progress through the action's journal-derived state.

**LOP-4 (MUST NOT, L2).** Without a task, an implementation MUST NOT weaken any requirement of the revision,
including journaling, the gate and recording the outcome. Synchronous delivery of a result does not replace
persisting it.

**LOP-5 (MUST, L2).** On the synchronous path, incomplete work MUST be observable as `running` or
`applying`. Recovery MUST continue under a new executor epoch in accordance with `ALC-26`. The revision
defines no second mechanism for long-running work without a task.

## 3. Progress Signal and Delivery Channels

**LOP-6 (MUST, L2).** A task status change MUST be the sole progress signal for a task-backed operation.
This revision neither specifies nor relies on other signals.

**LOP-7 (MUST NOT, L2).** The implementation MUST NOT promise a percentage complete and MUST NOT derive one
from a status channel. The pinned protocol supplies no percentage, and independent estimates would differ.

**LOP-8 (MUST, L2).** A task status change MUST be delivered by caller polling or by a counterparty
notification to which the caller subscribes. Both channels MUST represent the same signal. Polling is the
default. Notifications do not change the signal's contents.
RAG: ✅ 2026-07-27 — `findings/P1-mcp-final-delta.md`, section 13: The task extension page describes a push channel `notifications/tasks` with subscription via `subscriptions/listen`. "Polling is the default. If a server supports notifications, clients can rely on them instead of polling"; the statuses `working`/`input_required`/`completed`/`failed`/`cancelled` are confirmed verbatim. Method names belong to the extension and are not redefined (`OVR-4`).

**LOP-9 (MUST, L2, Not testable: the notification channel exists only for a peer advertising support, so the subscription vector cannot run for other peers).** An implementation MUST process a notified task status through the same path as a polled status. The same change MUST produce the same journal record through either channel.

## 4. Associating an Action with a Task

**LOP-10 (MUST, L2).** The implementation MUST persist a received task identifier in a `task_bound` event
before either the first poll or the first notification subscription, whichever comes first. Binding does not
change action state (`ALC-T23`, `ALC-T24`). Early persistence preserves the identifier across failures on
either path.

**LOP-11 (MUST NOT, L2).** The implementation MUST NOT rely on listing a counterparty's tasks to recover a
lost identifier. The pinned protocol offers no such recovery. The journal holds the binding recorded under
`LOP-10`.

## 5. Mapping Task Status to Journal Events

The table below is **normative**: each row corresponds to a rule marker, and if a row contains text that
deviates from the rule, the rule text itself is considered normative (`00_overview.md`, `OVR-7`). Status
names are taken from the contractor's task extension and are not redefined through revision.

| Task Status | What is logged | Action Status | Rule |
|:--|:--|:--|:--|
| `working` | nothing | remains unchanged | LOP-12 |
| `input_required` | `input_recorded` according to document `05` | `created` or `running` – transitions for `ALC-T2`, `ALC-T5` | LOP-13 |
| `input_required` for an action in the `applying` state | None | Typed error | LOP-14 |
| `completed` | `action_completed` | `completed` | LOP-12 |
| `failed` | `action_failed` | `failed` | LOP-12 |
| `cancelled` | `action_cancelled` when the guards in `ALC-T36`…`ALC-T38` hold | `cancelled` | LOP-12, LOP-25 |

**LOP-12 (MUST, L2).** The implementation MUST map observed task status to a journal record using the table
above. That table MUST be the sole definition of the mapping. An unlisted status MUST follow must-ignore in
document `09`: record it as observed without changing action state.

**LOP-13 (MUST, L2).** The implementation MUST handle `input_required` as clarification under document `05`.
A task payload is the fourth application of the same input mechanism defined in `CLR-8`.
RAG: ✅ 2026-07-27 — `findings/P1-mcp-final-delta.md`, section 12: The table of permitted queries incorporates the fourth method for obtaining the task payload, in addition to the three methods identified through reconnaissance.

**LOP-14 (MUST, L2).** An `input_required` status observed while the action is `applying` MUST produce a
typed error (document `09`) and MUST NOT start clarification. An external effect has already been requested,
and the request for more input is inconsistent with that work.

## 6. Lost Task Bindings and Reconciliation

**LOP-15 (MUST, L2).** Losing a task binding MUST append `task_binding_lost` with a reason from the closed
set `expired` and `unknown`. These are the two observable cases defined by `DR-01` §G4: the task expired, or
the counterparty does not know it.

**LOP-16 (MUST, L2).** The effect registry MUST determine the outcome of `task_binding_lost`. If no
`effect_requested` awaits an outcome, the action stays `running` (`ALC-T25`). If one does, the action enters
`reconciliation_required` (`ALC-T26`). Losing the binding does not establish that the action failed.

**LOP-17 (MUST NOT, L2).** In `reconciliation_required`, the implementation MUST NOT reapply an effect
automatically and MUST NOT interpret a missing response as evidence that the effect did not occur. In
addition to reading the registry under `ALC-25`, the implementation must establish the outcome before
retrying.

**LOP-18 (MUST, L2).** Leaving `reconciliation_required` MUST follow one of two paths: record the actual
outcome in `effect_confirmed` or `effect_failed` and return to `running` (`ALC-T27`, `ALC-T28`), or record
the inability to determine the outcome in `action_failed` and enter `failed` (`ALC-T30`).

**LOP-19 (MUST NOT, L2).** The implementation MUST NOT treat `reconciliation_required` as terminal and MUST
NOT complete the action successfully without an effect outcome. The transition table prohibits
`action_completed` in this state. On recovery, start a new epoch (`ALC-T29`) and reconcile again.

## 7. Cooperative Cancellation

**LOP-20 (MUST, L2).** A cancellation request MUST append `cancellation_requested`. The implementation MUST
derive “cancellation in force” from the presence of that event in the journal. Requesting cancellation does
not change action state (`ALC-T31`…`ALC-T35`).

**LOP-21 (MUST NOT, L2).** The implementation MUST NOT keep cancellation as an independent state field,
projection flag or extra action state. Derive cancellation from the journal. It is independent of the action
state.

**LOP-22 (MUST NOT, L2).** An implementation MUST NOT treat a cancellation request as revocable. The
`cancellation_requested` event is permanent. This revision has no consumer for revocation (`00_overview.md`,
`OVR-5`).

**LOP-23 (MUST NOT, L2).** The cancellation call acknowledges the intent and MUST NOT synchronously report
that cancellation completed. The actual outcome MUST be observed in the journal as `completed`, `failed` or
`cancelled`. Work can complete or fail after the request.

**LOP-24 (MUST NOT, L2).** An implementation MUST NOT infer that cancellation in force requires the
counterparty to stop work and MUST NOT prohibit an action from requesting an external effect after the
cancellation request. Cancellation is cooperative.

**LOP-25 (MUST NOT, L2).** The implementation MUST NOT record `action_cancelled` while an `effect_requested`
lacks an outcome. The transition table in document `03` allows entry to `cancelled` only from `created`,
`running` and `awaiting_confirmation` (`ALC-T36`…`ALC-T38`). Neither `applying` nor
`reconciliation_required` permits it. Record the effect outcome before cancellation.

## 8. Boundary: Scenario Cancellation and Execution

**LOP-26 (MUST, L2).** Revision `v1` defines cancellation for actions. Document `06` defines no `CANCELLED`
run outcome. An implementation MUST NOT infer scenario-run behavior for a cancelled step from this document.
Such a step is neither a semantic nor a technical failure under `SCN-6` and has no assigned failure route.

## 9. Schemas and Examples

`schema/task-binding.json` defines the task binding record and contains a private enumeration of the reasons
for the binding loss, as well as public enumerations for the delivery channel and task status. The schema
itself does not override the task format; it belongs to the counterparty extension (`OVR-4`). The derived
private variant resides in `schema/authoring/` and is generated by `tools/close_schema.py`.

**LOP-27 (MUST, L2).** The binding record MUST include the action and task identifiers. Record delivery
channel, observed status and reason for loss when observed. The implementation MUST NOT infer expiry,
ownership or work contents from the opaque task identifier.

Example 1 – Path above the task: The binding is recorded before the first status observation, the channel is
notifications (`LOP-10`, `LOP-8`).

```json
// example: task-binding.json
{
  "action_id": "act-9b02",
  "task_id": "task-5f7c1d",
  "channel": "notification",
  "observed_status": "working"
}
```

Example 2 – the same binding is lost: the counterparty responds that the task has expired, and the action
has `effect_requested` recorded without a result, so the action transitions to `reconciliation_required`
(`LOP-15`, `LOP-16`).

```json
// example: task-binding.json
{
  "action_id": "act-9b02",
  "task_id": "task-5f7c1d",
  "channel": "poll",
  "observed_status": "unknown_to_counterparty",
  "lost_reason": "expired"
}
```

Example 3 – The same action performed synchronously: there are no task extensions for the counterparty, no
binding is recorded, and the progress of the work is observed by checking the status of the action in its
log (`LOP-3`, `LOP-5`). The event below is a request for the external effect of the same action, recorded
before the attempt to apply it (`ALC-24`).

```json
// example: lifecycle-event.json
{
  "event_id": "ev-9b02-0004",
  "action_id": "act-9b02",
  "seq": 4,
  "expected_prev_seq": 3,
  "ts": "2026-09-05T11:02:47.310Z",
  "actor": { "type": "agent", "id": "agent-fina-1" },
  "kind": "effect_requested",
  "event_version": 1,
  "spec_rev": "v1",
  "epoch": 1,
  "payload": {
    "effect_id": "eff-payment-9b02",
    "idempotency_key": "at1:4d20ba6f11",
    "tool_name": "fina_payment_send"
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §G1 (Tasks – optional, but both paths must be implemented for conformance) | LOP-1, LOP-2, LOP-3, LOP-4, LOP-5 |
| §G2 (completion percentage not guaranteed; status change signal, two channels) | LOP-6, LOP-7, LOP-8, LOP-9 |
| §G3 (Task identifier is logged immediately) | LOP-10, LOP-11 |
| §G4 («Verification Required» state) | LOP-15, LOP-16, LOP-17, LOP-18, LOP-19 |
| §G5 (Cancellation is always cooperative) | LOP-20, LOP-21, LOP-22, LOP-23, LOP-24, LOP-25 |
| §E6 (The consumer-side mechanism is not introduced: cancellation action, initial state of the run is `CANCELLED`) | LOP-22, LOP-26 |
| §B1 (MRTR — the sole binding clarification; fourth point of the application) | LOP-13, LOP-14 |
| Boundary for scenario cancellation and data recording format | LOP-26, LOP-27, LOP-12 |

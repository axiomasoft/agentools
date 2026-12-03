# 03 — Action Lifecycle: The Journal as the Source of Truth, Worker Epochs, Snapshots and the Hash Chain

> Specification revision: `v1` (contents and status — `README.md`). The basis for the wire protocol is the MCP
> revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> and conformance levels are defined in `00_overview.md`; the vendor prefix and data key are defined in
> `01_extension-identity.md`; the descriptor format and effect class are defined in
> `02_tool-contract-profile.md`. Normative keywords are defined according to
> [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document describes the **lifecycle of an operation**: what constitutes its log, how the state is derived
from the log, what transitions are allowed, how non-deterministic input is handled, how two concurrently
running operations do not interfere with each other, how external effects are protected from being
re-executed by a "zombie" executor, and how the log remains verifiable.

This is the common core for both runtimes and the only deterministic model that can be ported between
languages. The strict replay code (Temporal model) compares generated commands **within a single runtime**:
two independent implementations in different languages cannot physically coexist. The "log each step and its
result, and replay by skipping completed steps" model is portable and verified using common vectors.
RAG: ✅ 2026-07-26 — R-11 §6: two incompatible deterministic models; Restate / DBOS / Inngest / Cloudflare Workflows provide a second, portable one; optimistic parallelism for **domain-specific** logging does not provide a ready solution – this is normalized here.

The default document level is `L1` (`00_overview.md` §4). There are two declared deviations: the snapshot
and the log chain – `L3`. The schemas for the document are: `schema/lifecycle-event.json`,
`schema/session-state.json`, `schema/effect-registry.json`.

---

## 1. Action, Journal and Fold

**ALC-1 (MUST, L1).** Every action MUST have an append-only event journal. The journal is authoritative for
the action. Any other store of action state is a projection of that journal.

**ALC-2 (MUST NOT, L1).** An implementation MUST NOT reconstruct action state by rerunning application code
under nondeterminism controls. Recovery reads and folds the journal. Strict execution replay is
runtime-specific and cannot be verified across PHP and Dart.

**ALC-3 (MUST, L1).** Action state MUST be a deterministic fold of the journal. The fold is a pure function
of the event sequence, producing the same state in PHP and Dart. It cannot consult clocks, randomness,
configuration or external systems.

**ALC-4 (MUST NOT, L1).** An implementation MUST NOT maintain an independently mutable action record from
which it derives or supplements the journal. The journal determines the state.

## 2. Event Envelope

**ALC-5 (MUST, L1).** An event envelope MUST contain `event_id`, `action_id`, `seq`, `expected_prev_seq`,
`ts`, `actor`, `kind`, `event_version`, `spec_rev` and `payload`. Only `epoch` and `prev_hash` can appear in
addition, under `ALC-27` and `ALC-35`. Other fields belong in `payload`.

**ALC-6 (MUST, L1).** Within one action, `seq` MUST start at the integer `1` and increase by one per event.
A gap indicates a missing record. The reader MUST reject the journal rather than fold a partial sequence.

**ALC-7 (MUST NOT, L1).** An implementation MUST NOT order events by `ts`. Only `seq` determines order. A
timestamp is a recorded observation of nondeterministic time (`ALC-17`), and comparing timestamps from
different sources establishes no ordering.

**ALC-8 (MUST, L1).** The `actor` field MUST distinguish an end user, an agent acting as a principal, and
the system, and MUST identify the subject. Document `10` specifies principal distinctions. This rule
specifies the envelope field.

**ALC-9 (MUST, L1).** The `kind` field is an open event-kind enumeration. Section 3 lists the kinds known to
this revision. Apply the must-ignore rule in document `09` to an unknown kind.

**ALC-10 (MUST, L1).** Each event MUST carry the producing revision in `spec_rev` (`00_overview.md`,
`OVR-23`). A reader encountering a `spec_rev` from another revision MUST refuse to fold the journal.

## 3. States and Complete Transition Table

There are five nonterminal and five terminal states.

| State | Terminal | Meaning |
|:--|:--|:--|
| `created` | no | Log opened, but the operator has not yet started the task |
| `running` | no | The process is running: scheduling, reading, and preparing a proposal. |
| `awaiting_confirmation` | no | The proposal has been submitted, but the decision regarding the gate has not been recorded (see document `04`) |
| `applying` | no | An external effect has been requested and its outcome has yet to be recorded |
| `reconciliation_required` | no | An external effect was requested and its outcome record was lost. Reconcile the effect ledger to determine what happened (document `07`). |
| `completed` | yes | The action was completed successfully |
| `rejected` | yes | The gate rejected: either the `reject` or `revoke` decision was made. |
| `expired` | yes | The deadline for a decision has expired (document `04`) |
| `failed` | yes | indicates that the operation has failed due to an unrecoverable error. |
| `cancelled` | yes | The action is cancelled based on a request to cancel before a successful outcome is recorded (document `07`) |

**ALC-11 (MUST, L1).** The action state enumeration MUST be closed and contain exactly the ten values in the
table above. The schemas express this as a closed set (`02_tool-contract-profile.md`, `TLP-28`). Adding a
state is intentionally breaking and requires a new dated revision following the `00_overview.md` `OVR-24`
deprecation window.

**ALC-12 (MUST, L1).** The transition table `ALC-T1`…`ALC-T38` below MUST be the sole authority on allowed
transitions. An implementation MUST reject an unlisted transition with a typed error. No analogous or
implied transitions are permitted.

**ALC-13 (MUST NOT, L1).** An implementation MUST NOT accept an event on an action in a terminal state.
Terminality is a property of the journal and is checked before any other guard (`ALC-16`).

**ALC-14 (MUST, L1).** A revision author introducing a state or transition elsewhere MUST add its row to
this document's table. An entry declared elsewhere alone does not establish a state or transition.

**ALC-15 (MUST, L1).** An implementation MUST record an unknown event kind in full and MUST NOT change
action state because of it. The event occupies its `seq` and participates in the hash chain without
performing a transition. The `ALC-12` rejection of unlisted transitions applies to known kinds.

**Event kinds.** `action_created`, `action_started`, `input_recorded`, `epoch_started`, `confirmation_requested`, `confirmation_resolved`, `effect_requested`, `effect_confirmed`, `effect_failed`, `action_completed`, `action_failed`, `task_bound`, `task_binding_lost`, `cancellation_requested`, `action_cancelled`.

| Transition | From | Event Type | To | Guard |
|:--|:--|:--|:--|:--|
| ALC-T1 | — (no action) | `action_created` | `created` | `seq` is 1, `expected_prev_seq` is 0 |
| ALC-T2 | `created` | `input_recorded` | `created` | — |
| ALC-T3 | `created` | `epoch_started` | `created` | Event epoch is greater than the current epoch |
| ALC-T4 | `created` | `action_started` | `running` | — |
| ALC-T5 | `running` | `input_recorded` | `running` | — |
| ALC-T6 | `running` | `epoch_started` | `running` | Event epoch is greater than the current epoch |
| ALC-T7 | `running` | `confirmation_requested` | `awaiting_confirmation` | The proposal has a deadline (specified in document `04`) |
| ALC-T8 | `running` | `effect_requested` | `applying` | No effect gate is required, or the `approve` decision is recorded. |
| ALC-T9 | `running` | `action_completed` | `completed` | — |
| ALC-T10 | `running` | `action_failed` | `failed` | — |
| ALC-T11 | `awaiting_confirmation` | `confirmation_resolved` | `running` | `approve` decision |
| ALC-T12 | `awaiting_confirmation` | `confirmation_resolved` | `rejected` | `reject` resolution |
| ALC-T13 | `awaiting_confirmation` | `confirmation_resolved` | `rejected` | `revoke` action |
| ALC-T14 | `awaiting_confirmation` | `confirmation_resolved` | `expired` | `expire` resolution |
| ALC-T15 | `awaiting_confirmation` | `confirmation_requested` | `awaiting_confirmation` | New proposal, previous one superseded (document `04`) |
| ALC-T16 | `awaiting_confirmation` | `epoch_started` | `awaiting_confirmation` | Event epoch is greater than the current epoch |
| ALC-T17 | `awaiting_confirmation` | `action_failed` | `failed` | — |
| ALC-T18 | `applying` | `effect_confirmed` | `running` | Event epoch equals the current epoch |
| ALC-T19 | `applying` | `effect_failed` | `running` | Event epoch equals the current epoch |
| ALC-T20 | `applying` | `effect_requested` | `applying` | An effect with a different `effect_id` but the same action |
| ALC-T21 | `applying` | `epoch_started` | `applying` | Event epoch is greater than the current epoch |
| ALC-T22 | `applying` | `action_failed` | `failed` | — |
| ALC-T23 | `running` | `task_bound` | `running` | — |
| ALC-T24 | `applying` | `task_bound` | `applying` | — |
| ALC-T25 | `running` | `task_binding_lost` | `running` | No recorded `effect_requested` is missing an outcome |
| ALC-T26 | `applying` | `task_binding_lost` | `reconciliation_required` | At least one recorded `effect_requested` lacks an outcome |
| ALC-T27 | `reconciliation_required` | `effect_confirmed` | `running` | Event epoch equals the current epoch |
| ALC-T28 | `reconciliation_required` | `effect_failed` | `running` | Event epoch equals the current epoch |
| ALC-T29 | `reconciliation_required` | `epoch_started` | `reconciliation_required` | Event epoch is greater than the current epoch |
| ALC-T30 | `reconciliation_required` | `action_failed` | `failed` | — |
| ALC-T31 | `created` | `cancellation_requested` | `created` | — |
| ALC-T32 | `running` | `cancellation_requested` | `running` | — |
| ALC-T33 | `awaiting_confirmation` | `cancellation_requested` | `awaiting_confirmation` | — |
| ALC-T34 | `applying` | `cancellation_requested` | `applying` | — |
| ALC-T35 | `reconciliation_required` | `cancellation_requested` | `reconciliation_required` | — |
| ALC-T36 | `created` | `action_cancelled` | `cancelled` | Cancellation is in effect |
| ALC-T37 | `running` | `action_cancelled` | `cancelled` | Cancellation is in effect and every recorded `effect_requested` has an outcome |
| ALC-T38 | `awaiting_confirmation` | `action_cancelled` | `cancelled` | Cancellation is in effect |

Each non-terminal state has at least one outgoing transition; no terminal state has any. A failure of a
single state does not manifest as: recovery after a failure returns the executor to the same state with a
new epoch (`ALC-T3`, `ALC-T6`, `ALC-T16`, `ALC-T21`), while the `failed` state describes an irrecoverable
outcome.

The diagram below is an illustrative example of the table; if the diagram differs from the table, the
normative table (`00_overview.md`, `OVR-7`) should be used.

```mermaid
stateDiagram-v2
    [*] --> created: action_created
    created --> running: action_started
    running --> awaiting_confirmation: confirmation_requested
    running --> applying: effect_requested
    running --> completed: action_completed
    running --> failed: action_failed
    awaiting_confirmation --> running: confirmation_resolved (approve)
    awaiting_confirmation --> rejected: confirmation_resolved (reject / revoke)
    awaiting_confirmation --> expired: confirmation_resolved (expire)
    awaiting_confirmation --> failed: action_failed
    applying --> running: effect_confirmed / effect_failed
    applying --> failed: action_failed
    applying --> reconciliation_required: task_binding_lost
    reconciliation_required --> running: effect_confirmed / effect_failed
    reconciliation_required --> failed: action_failed
    created --> cancelled: action_cancelled
    running --> cancelled: action_cancelled
    awaiting_confirmation --> cancelled: action_cancelled
```

## 4. Folding the Journal

**ALC-16 (MUST, L1).** The fold MUST check these guards in order: terminal state, `seq` continuity, matching
`expected_prev_seq`, event epoch, hash-chain integrity if enabled, and transition validity under §3. This
order determines the error returned when multiple guards fail.

The pseudocode below reproduces all the rules in this document; the `guard_of` value is calculated from the
"Guard" column of the transition table. While the pseudocode is informative, its deviation from the rules is
a flaw in the document, not a simplification of the explanation.

```text
def fold(events):                                            # ALC-3: pure function
    st = State(status=None, seq=0, epoch=0, prev_hash=None, inputs={}, effects={})
    for record in events:
        e = upcast(record)                                   # ALC-30: upcast on read
        if st.status in TERMINAL:
            reject("terminal_action")                        # ALC-13
        if e.seq != st.seq + 1:
            reject("sequence_gap")                           # ALC-6
        if e.expected_prev_seq != st.seq:
            reject("version_conflict")                       # ALC-21
        if e.kind in EFFECT_KINDS and e.epoch < st.epoch:
            reject("stale_epoch")                            # ALC-27
        if st.chain_enabled and e.prev_hash != st.prev_hash:
            reject("chain_broken")                           # ALC-37, level L3
        if e.kind not in KNOWN_KINDS:                        # ALC-15
            st.seq, st.prev_hash = e.seq, hash_of(e)
            continue
        target = TRANSITIONS.get(st.status, e.kind, guard_of(e))
        if target is None:
            reject("transition_not_in_table")                # ALC-12
        if e.kind == "epoch_started":
            st.epoch = e.payload.epoch                       # ALC-26
        if e.kind == "input_recorded":
            st.inputs[e.payload.name] = e.payload.value      # ALC-18
        if e.kind in EFFECT_KINDS:
            st.effects[e.payload.effect_id] = e.kind         # ALC-25
        st.status, st.seq, st.prev_hash = target, e.seq, hash_of(e)
    return st
```

## 5. Non-deterministic Input

**ALC-17 (MUST, L1).** An implementation MUST record nondeterministic input in the immutable payload of an
`input_recorded` event before use. The exhaustive list comprises model results, current-time observations,
random values (including generated identifiers), idempotency keys and external system responses.

**ALC-18 (MUST NOT, L1).** During recovery an implementation MUST NOT recompute nondeterministic input. It
reads recorded values from the journal without calling the model, clock or random generator again.

**ALC-19 (MUST, L1).** Step names and effect identifiers MUST be deterministic. They MUST NOT depend on
time, randomness or the attempt number. Otherwise the effect registry (`ALC-25`) cannot recognize a retry
after failure.

## 6. Optimistic Parallelism for the Journal

**ALC-20 (MUST, L1).** Each append MUST carry `expected_prev_seq` equal to the last `seq` observed by the
writer, or `0` for the action's first event.

**ALC-21 (MUST, L1).** The journal MUST reject an append whose `expected_prev_seq` differs from the actual
last `seq` with a typed version-conflict error. Callers MUST be able to distinguish this from invalid
arguments and a confirmation refusal. Document `09` defines the code.

**ALC-22 (MUST, L1).** On a version conflict, the caller MUST reread the journal, fold the current state and
make a fresh decision. A concurrent event may have invalidated the previous decision.

**ALC-23 (MUST NOT, L1).** An implementation MUST NOT retry a rejected append with a new `expected_prev_seq`
without folding the state again. It MUST NOT work around the conflict by creating a second action for the
same intent. Both approaches can duplicate work.

## 7. Effect Ledger and Worker Epoch

Restarting re-applies the step **from the beginning** in all disassembled durable systems, so the
application path must start with checking whether the effect has already been applied. Two different
mechanisms are used against two different types of duplication: an idempotent key (document `09`) protects
against duplication of the **request**, while the executor epoch protects against duplication of the
**executor** after switching.
RAG: ✅ 2026-07-26 — R-11 §6, §9: Restarting resumes the step from the beginning; the "fencing" epoch is a separate mechanism from the idempotent key (Kleppmann pattern); exactly-once semantics at the boundary of any arbitrary external effect are not achievable by any single system.

**ALC-24 (MUST, L1).** The implementation MUST bracket an external effect with registry events: persist
`effect_requested` before attempting the effect, then record exactly one of `effect_confirmed` and
`effect_failed`. Without a requested event, the registry cannot distinguish an unrecorded attempt from no
attempt.

**ALC-25 (MUST, L1).** Before retrying, the implementation MUST read the action's effect registry and MUST
NOT repeat an effect already recorded as `effect_confirmed`. For an `effect_requested` without an outcome,
it MUST establish the outcome with the counterparty or record a refusal. It may not apply the effect a
second time.

**ALC-26 (MUST, L1).** Every recovery after a failure MUST assign a fresh executor epoch, a monotonically
increasing integer recorded in `epoch_started`. Epochs MUST NOT be reused and MUST NOT decrease.

**ALC-27 (MUST, L1).** Effect registry events MUST carry the writer's `epoch`. The journal MUST reject an
event from an epoch older than the action's current epoch, including one submitted by a worker that kept
running after takeover.

**ALC-28 (MUST NOT, L1).** An implementation MUST NOT combine the executor epoch with the idempotency key
and MUST NOT derive one from the other. The key distinguishes repeated requests. The epoch distinguishes
successive executors.

## 8. Event Versioning and Upcasting

**ALC-29 (MUST, L1).** Every event MUST carry an integer `event_version`, starting at `1` and versioned
independently for each event kind.

**ALC-30 (MUST, L1).** The reader MUST apply the upcaster chain from the record's `event_version` to the
current version of that kind. Each upcast is a pure function of the record and MUST NOT consult external
data sources.

**ALC-31 (MUST NOT, L1).** An implementation MUST NOT modify or delete a recorded event, including to fix a
mistake or persist an upcast. Corrections append a new event. Upcasting takes place on read.

## 9. Snapshot as a Projection

**ALC-32 (MAY, L3).** An implementation MAY store a snapshot, a state projection with a lifecycle
independent of the journal, to avoid reading a long journal from the start on every recovery. This is level
`L3`, because snapshots optimize recovery cost. A core implementation that always folds the full journal
remains conforming and interchangeable.

**ALC-33 (MUST, L3).** A snapshot MUST carry the `seq` at which it was built and its `spec_rev`. Recovery
MUST resume folding at `seq` plus one. This is level `L3`, because the requirement applies only to
implementations with snapshots (`ALC-32`).

**ALC-34 (MUST NOT, L3).** A snapshot MUST NOT be authoritative. If it differs from a journal fold, use the
fold and discard and rebuild the snapshot. Storing a snapshot MUST NOT truncate the journal. This is level
`L3`, because the rule governs snapshots declared under `ALC-32`.

## 10. Journal Hash Chain

Automated event logging throughout the system's lifecycle is required by the specification, but the format,
retention period, and storage protection are not explicitly defined. The described countermeasure against
tampering with the log – a chain of hashes with signed checkpoints – ensures that exactly what the two
implementations must agree upon is normalized: the hash input and its canonicalization order. The retention
period, physical storage, and access model are defined by the consumer's policy (`00_overview.md` §9).
RAG: ✅ 2026-07-26 – R-11 §11: The EU AI Act, Article 12 (effective August 2, 2026), requires automatic logging of events and does not specify a format; OWASP MCP08 recommends the countermeasure "cryptographic hash chaining + signed checkpoints".

**ALC-35 (MUST, L3).** Each journal record MUST carry `prev_hash`, the hash of the previous record for the
same action, except that the first record omits the field. Its absence identifies the start of the chain.
This is level `L3`, because the chain provides audit-grade integrity. Core implementations can interoperate
without it.

**ALC-36 (MUST, L3).** The record hash input MUST be the event envelope without `prev_hash` and MUST be
JCS-canonicalized in the order specified by document `08`. Store the hash as a string matching
`^sha-256:[0-9a-f]{64}$`. Changing algorithms requires a new revision. This is level `L3`, because it
defines the hash in `ALC-35`.

**ALC-37 (MUST, L3).** Chain verification MUST recompute hashes starting with the action's first record. A
mismatch MUST produce a journal integrity refusal distinct from a version conflict or validation failure, so
record modification is observable. This is level `L3`, because it verifies the chain declared by `ALC-35`.

## 11. Schemas and Examples

`schema/lifecycle-event.json` defines the event envelope and uses a single `$defs` node to specify the event
type and actor type. `schema/session-state.json` defines the snapshot and contains a closed enumeration of
states. `schema/effect-registry.json` defines the projection of the effect registry. The `payload` structure
depends on the event type and is governed by the rules in this document: the event envelope leaves the
`payload` open, because closing it would reduce the rules to the schema and make the schema more rigid. The
derived closed variants are located in `schema/authoring/` and are generated by `tools/close_schema.py`.

Example 1 – Creating an action: The first event in the log, `seq` is 1, and `expected_prev_seq` is 0.

```json
// example: lifecycle-event.json
{
  "event_id": "ev-7f31-0001",
  "action_id": "act-7f31",
  "seq": 1,
  "expected_prev_seq": 0,
  "ts": "2026-09-03T09:14:22.118Z",
  "actor": { "type": "user", "id": "u-1042" },
  "kind": "action_created",
  "event_version": 1,
  "spec_rev": "v1",
  "payload": {
    "tool_name": "fina_payment_send",
    "side_effect": "irreversible"
  }
}
```

Example 2 – Rejected addition: The writer observes that the sequence number (`seq`) is 4 and asserts that
`expected_prev_seq` should also be 4. However, the concurrent write has already brought the sequence number
to a value of `seq` equal to.
5. The journal rejects the event as a version conflict (`ALC-21`), and the caller is required to reread the
journal and roll back the state (`ALC-22`), rather than repeating the same entry with a new value
(`ALC-23`).

```json
// example: lifecycle-event.json
{
  "event_id": "ev-7f31-0005",
  "action_id": "act-7f31",
  "seq": 5,
  "expected_prev_seq": 4,
  "ts": "2026-09-03T09:15:03.402Z",
  "actor": { "type": "agent", "id": "agent-fina-1" },
  "kind": "effect_requested",
  "event_version": 1,
  "spec_rev": "v1",
  "epoch": 2,
  "payload": {
    "effect_id": "eff-payment-1",
    "idempotency_key": "at1:9c1f4b7e2d",
    "tool_name": "fina_payment_send"
  }
}
```

Example 3 – A Legacy Issue: The executor of Epoch 2 records the effect after the action is resumed in Epoch
3. The journal rejects the event (`ALC-27`), without checking either `seq` or the transition: the zombie
executor cannot confirm the effect applied by its successor.

```json
// example: lifecycle-event.json
{
  "event_id": "ev-7f31-0009",
  "action_id": "act-7f31",
  "seq": 9,
  "expected_prev_seq": 8,
  "ts": "2026-09-03T09:21:44.005Z",
  "actor": { "type": "system", "id": "worker-a3" },
  "kind": "effect_confirmed",
  "event_version": 1,
  "spec_rev": "v1",
  "epoch": 2,
  "payload": {
    "effect_id": "eff-payment-1",
    "external_ref": "pay-2026-09-03-8871"
  }
}
```

Example 4 – Snapshot of an action waiting for a gate decision: The projection uses `seq`, from which the
fold (`ALC-33`) will continue.

```json
// example: session-state.json
{
  "action_id": "act-7f31",
  "status": "awaiting_confirmation",
  "seq": 6,
  "spec_rev": "v1",
  "epoch": 3,
  "projected_at": "2026-09-03T09:16:10.900Z"
}
```

Example 5 – Effect Registry Projection: Based on this, the application path determines whether to repeat the
effect or not (`ALC-25`).

```json
// example: effect-registry.json
{
  "action_id": "act-7f31",
  "effects": {
    "eff-payment-1": {
      "effect_id": "eff-payment-1",
      "tool_name": "fina_payment_send",
      "status": "requested",
      "epoch": 3,
      "requested_seq": 7,
      "idempotency_key": "at1:9c1f4b7e2d"
    }
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §C1 (Log – Truth, Replay – Projection) | ALC-1, ALC-2, ALC-3, ALC-4, ALC-16 |
| §C2 (non-deterministic input as an immutable payload) | ALC-7, ALC-17, ALC-18, ALC-19 |
| §C3 (Optimistic, Log-Based Parallelism) | ALC-20, ALC-21, ALC-22, ALC-23 |
| §C4 (Effects Register and Fencing Epoch) | ALC-24, ALC-25, ALC-26, ALC-27, ALC-28 |
| §C5 (Event Versioning and Upcasting) | ALC-29, ALC-30, ALC-31 |
| §C6 (Snapshot isolated from log) | ALC-32, ALC-33, ALC-34 |
| §C7 (journal hash chain) | ALC-35, ALC-36, ALC-37 |
| Event envelope and transition table as the sole carrier | ALC-5, ALC-6, ALC-8, ALC-9, ALC-10, ALC-11, ALC-12, ALC-13, ALC-14, ALC-15 |

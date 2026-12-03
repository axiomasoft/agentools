# 05 – Clarification: Clarification as a primitive and the only binding for MRTR

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary, and
> conformance levels are defined in `00_overview.md`; the states of operation and the transition table are in
> `03_action-lifecycle.md`; and the confirmation gate is in `04_confirmation.md`. Key words related to
> normative requirements are defined according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document normalizes **clarification** – the request for a missing parameter to trigger – and its
**unique** binding to the MRTR (Multiple Response Trigger and Response) protocol's mechanism. The subject of
the document is not defined by the mechanism, but by the boundary: clarification and confirmation are
presented to the user in the same way, and therefore are mixed in implementations, while their properties
are opposite. Clarification exists within a single logical call, its state is maintained by the
counterparty, and its longevity is not guaranteed by the protocol; confirmation hangs for hours or days, and
its state is maintained by our log. It would be better to guarantee both simultaneously: confirmation would
lose its longevity, while clarification would lose its cost-effectiveness.

The pinned protocol already defines repeated calls carrying input responses. The revision specifies
their role in an action, the journal record and the boundary with confirmation.

The default document level is `L2` (`00_overview.md` §4); there are no declared deviations. The schema for
the document is `schema/clarification.json`.

---

## 1. Document Boundaries

The document clarifies the primitive, its binding, the round's entry in the log, form mode restrictions, and
the boundary with confirmation. It **does not** standardize: the gate before recording and its associated
decisions (document `04`), the state of action and transitions between them (document `03` – only references
to markers), error codes, and the `must-ignore` rule (document `09`), long operations and tasks (document
`07`), or the client implementation (SDK phases).

## 2. Defining a Primitive

**CLR-1 (MUST, L2).** An implementation MUST treat clarification as a request for a missing parameter within
one logical tool call. It MUST NOT infer a gate requirement from clarification. Policy derives the gate from
effect class (`04_confirmation.md`, `CNF-2`), and clarification can neither create nor remove it.

**CLR-2 (MUST, L2).** The state of an unfinished clarification MUST be the opaque request state issued by
the counterparty. An implementation MUST NOT resume an unfinished dialogue from the action journal. The
journal records completed rounds as nondeterministic input (`03_action-lifecycle.md`, `ALC-17`), showing
what was asked and answered without granting authority to resume.

**CLR-3 (MUST NOT, L2).** An implementation MUST NOT assume that request state survives a counterparty
restart. If it is lost, the implementation MUST restart preparation and include any answers already received
in the new arguments. It MUST NOT treat lost request state as action failure. The action stays in its
previous state.

**CLR-4 (MUST, L2).** Clarification MUST return a set of responses to input requests. An implementation MUST
NOT treat a response as a gate decision. The decisions defined in `04_confirmation.md` (`CNF-25`) do not
include an input response.

**CLR-5 (MUST, L2).** If the caller does not repeat the call, the action MUST stay in its pre-round state.
An unfinished dialogue adds no state or transition beyond `03_action-lifecycle.md` `ALC-11` and its
transition table. A round is recorded without changing state.

The table below is **normative**: each row corresponds to a rule marker, and if a row contains text that
deviates from the rule, the rule text itself is considered normative (`00_overview.md`, `OVR-7`).

| Property | Confirmation (document `04`) | Clarification (this document) | Rule |
|:--|:--|:--|:--|
| Purpose | Gate before an external effect | Missing call parameter | CLR-1 |
| State | Action journal | Peer’s opaque request state | CLR-2 |
| Duration | Survives restart and can span hours or days | One logical call, with no durability guarantee | CLR-3 |
| Outcome | Gate decision from a closed set | Responses to input requests | CLR-4 |
| Pending | Action awaits a decision | Action retains its prior state | CLR-5 |

## 3. MRTR Binding

**CLR-6 (MUST, L2).** The only clarification binding MUST be the pinned protocol's multi-round-trip request
mechanism (MRTR): an input-required result followed by a call to the same tool with the answers. This
revision defines no second binding or unused extension point for a future transport (`00_overview.md`,
`OVR-4`, `OVR-5`).

**CLR-7 (MUST, L2).** A clarification result MUST carry `resultType` equal to `input_required` and a map of
input requests, each key identifying one requested input. The pinned protocol defines the result members.
The revision adds none.

**CLR-8 (MUST NOT, L2).** An implementation MUST NOT expect an input-required result outside the four
operations permitted by the pin: getting a prompt, reading a resource, calling a tool and retrieving a task
payload. Document `07` covers the fourth operation, which uses the same mechanism through the tasks
extension.

**CLR-9 (MUST NOT, L2).** The caller MUST NOT parse, alter or assume anything about request-state contents.
It returns the opaque value exactly as received. The counterparty may change its format without notice,
including how it represents deadlines, principals or arguments.

**CLR-10 (MUST, L2).** The follow-up call MUST have a JSON-RPC identifier distinct from the call that
requested the input. Reusing an identifier would make a follow-up indistinguishable from retrying the
original call and is prohibited by the protocol.

**CLR-11 (MUST, L2).** The follow-up call MUST present the request state for the round it answers. It MUST
address each answer using the corresponding input-request key from that round. This binds responses to their
requests.

**CLR-12 (MUST, L2).** An implementation MUST NOT assume a protocol limit on the number of rounds. If the
runtime imposes a round budget, exhausting it MUST produce a typed tool execution error identifying the
exhausted budget (document `09`).

**CLR-13 (MAY, L2).** A caller MAY choose not to follow up after an input-required result. The counterparty
MUST NOT treat that as action failure and MUST NOT retain resources for the call beyond the request state's
lifetime.

## 4. Round Logging

**CLR-14 (MUST, L2).** Every completed clarification round MUST be recorded as an `input_recorded` event
under `03_action-lifecycle.md` transitions `ALC-T2` and `ALC-T5`, with the round record from
`schema/clarification.json` as its payload. Human answers are nondeterministic inputs needed to reproduce
the preview and fold (`ALC-17`).

**CLR-15 (MUST, L2).** The round record MUST include the direction (request or response), round number
starting at one, and a snapshot of the protocol members as observed. The implementation MUST NOT normalize,
translate or shorten an answer when recording it.

## 5. Form Mode Restrictions

**CLR-16 (MUST, L2).** A form-mode input request MUST use a flat object with primitive properties. For
nonprimitive input, including nested objects and arrays of objects, an implementation MUST split the request
into rounds or obtain the input outside clarification.

**CLR-17 (MUST NOT, L2).** An implementation MUST NOT encode a composite value as a string to circumvent
form-mode restrictions. Examples include serialized documents, delimited lists and key-value pairs. The
request schema cannot validate the encoded structure.

## 6. Result Type Identifier

**CLR-18 (MUST, L2).** On an unknown `resultType`, the caller MUST preserve the entire result without loss
under document `09`'s must-ignore rule. It MUST NOT treat it as either call completion or clarification. The
call ends with a typed error because the result shape is unknown.

**CLR-19 (MUST, L2).** When a call result omits `resultType`, the implementation MUST interpret it as
`complete`. This is the pinned protocol default and permits interoperability with peers that omit the field.

## 7. Boundary with Confirmation

**CLR-20 (MUST NOT, L2).** An implementation MUST NOT convey a gate decision in an input response. A
confirmation token MUST NOT be sent as a clarification response. It travels only as an ordinary tool-call
argument (`04_confirmation.md`, `CNF-17`). The corresponding confirmation rule is `04_confirmation.md`
`CNF-1`.

**CLR-21 (MUST NOT, L2).** An implementation MUST NOT substitute a clarification round for presenting the
proposal preview (`04_confirmation.md`, `CNF-11`). Asking for agreement is a confirmation operation and
requires the token, decision deadline and decision audit record.

## 8. Schemas and Examples

`schema/clarification.json` describes the **round** of clarification and contains a closed enumeration of
the round direction and an open enumeration of the result type. The schema does not define the internal
format of input requests and responses; this is defined by the "ping" protocol, and the captured data is
stored as observed. The derived closed version resides in `schema/authoring/` and is generated by
`tools/close_schema.py`.

Example 1: A round recorded with the `input_required` flag: the counterparty requested missing input and
issued an opaque request state (`CLR-7`, `CLR-9`).

```json
// example: clarification.json
{
  "action_id": "act-91c4",
  "clarification_id": "clr-91c4",
  "round": 1,
  "direction": "request",
  "call_id": "rpc-4417",
  "result_type": "input_required",
  "request_state": "rs1.eyJ2IjoxfQ.b3BhcXVl",
  "input_requests": {
    "counterparty_id": {
      "mode": "form",
      "title": "The counterparty is ambiguous. Select the payment recipient.",
      "schema": {
        "type": "string",
        "enum": ["cp-3391", "cp-3392"]
      }
    }
  }
}
```

Example 2 – Round 2 response: The subsequent call repeated the same request state, addressed the response
using the same key, and received a new JSON-RPC identifier (`CLR-10`, `CLR-11`).

```json
// example: clarification.json
{
  "action_id": "act-91c4",
  "clarification_id": "clr-91c4",
  "round": 1,
  "direction": "response",
  "call_id": "rpc-4418",
  "request_state": "rs1.eyJ2IjoxfQ.b3BhcXVl",
  "input_responses": {
    "counterparty_id": "cp-3391"
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §B1 (Note: This is a separate primitive, MRTR – its only binding) | CLR-1, CLR-2, CLR-3, CLR-4, CLR-5, CLR-6, CLR-7, CLR-8, CLR-9, CLR-10, CLR-11, CLR-12, CLR-13, CLR-20, CLR-21 |
| §B1 (boundary between "clarification" and "gate" from the clarification side) | CLR-1, CLR-4, CLR-20, CLR-21 |
| §C2 (non-deterministic input is logged) | CLR-14, CLR-15 |
| §E2 (open enumeration of result type attributes) | CLR-18, CLR-19 |
| §E6 (Binding Uniqueness: Expansion point only in conjunction with the consumer) | CLR-6 |

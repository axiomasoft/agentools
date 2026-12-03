# 09 – Idempotency & Errors: Client Key, Argument Hash, Three States, String Codes, Must-Ignore

> Specification revision: `v1` (contents and status — `README.md`). The basis for the wire protocol is the MCP
> revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> and conformance levels are defined in `00_overview.md`; the call extension block and `descriptor_digest` are
> defined in `02_tool-contract-profile.md`; the action lifecycle, effect registry, and version conflict are
> defined in `03_action-lifecycle.md`; the confirmation token and four rejection scenarios are defined in
> `04_confirmation.md`; the step rejection classes and limits are defined in `06_scenarios.md`; JSON
> canonicalization is defined in `08_audit-observability.md`. Normative keywords are defined according to
> [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document normalizes **the idempotency of application** and **the error model**: a client key and a
separate argument fingerprint, a closed triple of deduplication states, two independent timers, a two-level
error model with string codes, an open enumeration form, a "must-ignore" rule, and an observed value stage
carrier.

The document's specifications are based on three facts:

First: the call deduplication mechanism does not use any protocol-defined features – the entire layer is our own, and there is nothing to borrow here.

Second: neither the protocol core nor JSON-RPC explicitly require ignoring unknown values – this is simply a consequence of the open signature type in the protocol, so the `must-ignore` rule must be implemented by the revision itself, otherwise, extensibility depends on the output, not the standard.

Third: the protocol's error code allocation policy is normative and has already caused implementations to renumber their codes, so the revision's own codes are string-based, and the protocol's numerical range is entirely closed to us.
RAG: ✅ 2026-07-26 — R-11 §9: The protocol does not contain idempotency or call deduplication mechanisms; the draft `draft-ietf-httpapi-idempotency-key-header-07` and three standard providers (Stripe, Adyen, PayPal) agree on an **immediate** response to a competing request instead of a blocking wait; the lifespan of the deduplication record is a business risk function (24 hours, 7 days, up to 45 days), and this is a **different** timer than the resolution wait time for the gate. R-11 §5: Neither JSON-RPC nor the core protocol contains an explicit requirement to ignore the unknown; the preservation requires retaining the entire message, including unknown fields. R-11 §1, §8: The range `-32000..-32099` is closed by the protocol policy; the format of the error object is similar to [RFC 7807](https://www.rfc-editor.org/rfc/rfc7807).

The default document level is `L1` (`00_overview.md` §4). The declared deviation is: the value lifecycle –
`L2`. Schemas for the document are `schema/idempotency.json` and `schema/error.json`.

---

## 1. Document Boundaries

The document possesses the idempotency key and argument fingerprint, the duplication record state and its
lifetime, the separation of protocol and execution errors, the error object format, a list of revision codes
and their mapping to the step failure class, the open enumeration format, the "must-ignore" rule, and the
stage value carrier.

It **does not** normalize: the canonicalization of JSON and its invariants (document `08` is the sole
carrier; the actual document references it and does not redefine it), the gate mechanism, the token, and the
audit solution composition (document `04`), the event envelope, the roll-up, and the transition table
(document `03`), the step failure routes and the calculator limits (document `06`), the mandatory GREASE
vectors and the corpus (document `11` and the corpus phase), and the duplication storage (SDK)
implementation.

**This document does not define any new states or transitions.** The three states described below –
**deduplication state** – are not states of action; they are observed when a key is granted at the tool
boundary, and they do not appear in the `ALC-11` list or add new rows to the `03` transition table.
Therefore, the responsibility of `ALC-14` in this context is irrelevant.

## 2. Idempotency Key and Argument Fingerprint

The key and the fingerprint address different questions. The key answers "is this the same intent," and only
the caller knows this. The fingerprint answers "are these the same arguments," and both parties calculate it
identically. A server-deterministic hash used as a key breaks down in a legitimate repetition where
insignificant fields have changed, creating the risk of semantic collision between two different intents
with identical arguments.

**IDE-1 (MUST, L1).** The caller MUST generate the commit idempotency key and MUST present the same key on
every retry of the same intent. A new key identifies another intent and can produce a duplicate domain
record (`SCN-8`, `SCN-25`).

**IDE-2 (MUST NOT, L1).** The implementation MUST NOT derive the key by hashing call arguments or supply its
own value for a missing key. Identical arguments can describe distinct intents, and incidental arguments can
change between attempts.

**IDE-3 (MUST, L1).** The caller MUST send the key in the `idempotency_key` field of the call extension
block `_meta["dev.agentools/action"]` and MUST NOT pass it as a regular tool argument. This rule introduces
the field under `TLP-12`.

**IDE-4 (MUST, L1).** The key MUST match `^at1:[A-Za-z0-9_-]{8,128}$`. The `at1` prefix versions both the
uniqueness scope (`IDE-5`) and the argument comparison contract (`IDE-15`). Changing either requires a new
prefix (`at2:`) and preserves the meaning of older records. Implementations MUST NOT compare keys across
generations.

**IDE-5 (MUST, L1).** Key uniqueness MUST be scoped to the tenant, tool name and key tuple. The caller
ensures uniqueness for its tenant and tool. The implementation MUST NOT expand the scope globally or narrow
it to a session.

**IDE-6 (MUST, L1).** The argument fingerprint MUST be calculated using the following formula.

```
args_fingerprint = "sha-256:" + hex( SHA-256( JCS( <call arguments> ) ) )
```

Here `JCS(·)` is the canonical form from document `08` (`AOB-32`) and `hex(·)` produces 64 lowercase
hexadecimal digits. This formula is defined once. The input consists of domain arguments. The reserved
confirmation token argument (`CNF-17`) and the `_meta` block MUST NOT be included.

**IDE-7 (MUST, L1).** Both phases MUST exclude the token from the fingerprint input in the same way. The
token exists only at commit. Exclusion lets `args_hash_at_decision` and `args_hash_at_commit` match under
`CNF-38`.

**IDE-8 (MUST NOT, L1).** Implementations MUST NOT use the argument fingerprint as the primary deduplication
identifier or use it to resolve a key. Its purpose is to detect reuse of a key with different arguments
(`IDE-15`).

**IDE-9 (MUST, L1).** A call to a tool that declares `idempotent_commit` (`TLP-15`) MUST return the tool
execution error `agentools.validation.idempotency_key_missing` when the key is absent.

## 3. Deduplication Record States

**IDE-10 (MUST, L1).** Resolving a key at the tool boundary MUST yield exactly one of `new`,
`duplicate_completed` and `concurrent_in_flight`. The closed list is defined solely by
`schema/idempotency.json#/$defs/DedupState`. Implementations MUST NOT introduce a fourth state.

**IDE-11 (MUST, L1).** A `new` result MUST mean that the record did not exist and this same resolution
created it atomically. Storage uniqueness MUST enforce atomicity. A separate existence check followed by
insertion admits a race.

**IDE-12 (MUST, L1).** A `duplicate_completed` result MUST mean that work has completed for the key. The
implementation MUST return the stored result unchanged, including any error, without executing the work
again.

**IDE-13 (MUST NOT, L1).** Implementations MUST NOT introduce a separate state for completed work that
failed or admit a fresh run under the same key. Retrying execution after a stored failure requires a new
key.

**IDE-14 (MUST, L1).** A `concurrent_in_flight` result MUST mean that work is already running for the key.
The implementation MUST immediately return the tool execution error
`agentools.conflict.idempotency_in_flight`. The caller can retry later.

**IDE-15 (MUST NOT, L1).** Implementations MUST NOT wait for a concurrent request to finish, including by
blocking, polling inside the call or enabling an optional wait mode. The caller decides when to retry.

**IDE-16 (MUST, L1).** Presenting the same key with a different argument fingerprint MUST produce the
distinct code `agentools.validation.idempotency_key_reuse`. The concurrency code in `IDE-14` identifies a
different failure.

**IDE-17 (MUST, L1).** The deduplication record MUST carry the first presentation's argument fingerprint and
a digest of the stored result. Byte equality for both MUST use the canonicalization in document `08`.

## 4. Two Independent Timers

**IDE-18 (MUST, L1).** Deduplication record lifetime and gate decision timeout (`04_confirmation.md`) MUST
be separate implementation parameters. Implementations MUST NOT derive either one from the other.

**IDE-19 (MUST, L1).** The deduplication record lifetime MUST be at least the sum of the gate decision
timeout and the implementation's declared client retry window.

**IDE-20 (MUST NOT, L1).** Revision authors MUST NOT prescribe one numeric record lifetime for all actions.
The implementation declares a value for each action class according to its business risk.

**IDE-21 (MUST, L1).** Resolving a key whose record has expired MUST yield `new`. The implementation MUST
NOT return the result stored in the expired record.

## 5. Two-Level Error Model

**IDE-22 (MUST, L1).** Implementations MUST distinguish protocol failures at transport or JSON-RPC level
before tool execution from domain or validation failures of a tool call. A protocol failure replaces the
result. A tool execution failure arrives in the result.

**IDE-23 (MUST, L1).** A tool execution failure MUST be returned as a call result marked as an error with a
model-readable structured body conforming to `schema/error.json`.

**IDE-24 (MUST NOT, L1).** Implementations MUST NOT return a tool execution failure as a protocol error or
disguise a protocol failure as a tool error object.

**IDE-25 (MUST, L1).** An error object MUST carry `code`, `category`, `retryable` and `title`. The fields
`detail`, `context` and `example_of_valid_call` are optional. As in
[RFC 7807](https://www.rfc-editor.org/rfc/rfc7807), the title describes the failure class and the detail
explains the instance. The string code plays the role of `type`.

**IDE-26 (MUST, L1).** The string `code` MUST have the form `<vendor>.<category>.<slug>` with the middle
segment equal to `category`. The `slug` uses lowercase with underscores and is stable across revisions. The
runtime MUST check the category equality in addition to the per-field schema constraints.

**IDE-27 (MUST NOT, L1).** Implementations MUST NOT assign application errors numbers in `-32768..-32000`.
Protocol policy reserves `-32020..-32099` and closes `-32000..-32019` to new codes. Application numeric
codes go outside the reserved range.

> Informative. The PING protocol assigns the error codes `-32003` and `-32004` to its own errors, which fall
> within the range specified by the protocol text. This discrepancy between the protocol text and its own
> schema is not our error: the restriction on `IDE-27` relies on the entire range policy and is independent of
> specific, incorrect numbers. The protocol conformance test, which compares codes with the actual protocol
> server, must expect the actual numbers, not those specified in the text.
> RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 5 (`schema.json`, commit `9d700ed6`): `MissingRequiredClientCapabilityError` = `-32003`, `UnsupportedProtocolVersionError` = `-32004`.

**IDE-28 (MUST, L1).** The `retryable` flag MUST describe the individual failure's recoverability and MUST
take precedence over the category default.

**IDE-29 (MUST, L1).** The `context` MUST already have personal data masked and follow the composition
allowed by `AOB-14`. An `example_of_valid_call` MUST illustrate a valid call without echoing rejected
arguments.

## 6. Revision Error Codes

**IDE-30 (MUST, L1).** Revision error codes MUST have a single enumeration at
`schema/error.json#/$defs/ErrorCode`, referenced through `$ref`. Inline copies are prohibited, including
byte-identical copies.

**IDE-31 (MUST, L1).** Each revision error code MUST name the rule that produces it. The table below MUST be
the sole mapping. A code without a producer has no place in the revision (`OVR-5`).

| Code | Category | Producer | When it occurs |
|:--|:--|:--|:--|
| `agentools.validation.idempotency_key_missing` | `validation` | `IDE-9` | Calling the tool with `idempotent_commit` without a key |
| `agentools.conflict.idempotency_in_flight` | `conflict` | `IDE-14` | An operation is already in progress for the same key. |
| `agentools.validation.idempotency_key_reuse` | `validation` | `IDE-16` | The same key is presented with different argument values. |
| `agentools.conflict.version_conflict` | `conflict` | `ALC-21` | `expected_prev_seq` does not match the actual number of the last event |
| `agentools.precondition.descriptor_drift` | `precondition` | `TLP-22` | The descriptor's description has changed between preparation and application. |
| `agentools.precondition.confirmation_args_mismatch` | `precondition` | `CNF-18`, `CNF-38` | Token arguments mismatch with provided arguments |
| `agentools.precondition.confirmation_expired` | `precondition` | `CNF-19` | Token expired at the time of application |
| `agentools.precondition.confirmation_token_spent` | `precondition` | `CNF-20` | Confirmation token has been used again |
| `agentools.permission.confirmation_principal_mismatch` | `permission` | `CNF-21` | The token was presented by a principal different from the one covered by the permission. |
| `agentools.permission.foreign_access_token` | `permission` | `SEC-3` | The access token was issued for a different implementation. |
| `agentools.precondition.extension_unsupported` | `precondition` | `EXT-15` | The extension is required for the operation, but the counterparty has not declared it. |
| `agentools.budget.clarification_rounds_exhausted` | `budget` | `CLR-12` | Clarification rounds budget exhausted by the runtime. |
| `agentools.validation.unknown_result_type` | `validation` | `CLR-18` | The result type is unknown, and the result format is not defined. |
| `agentools.budget.limit_exceeded` | `budget` | `SCN-21` | Indicates that the expression evaluator, scenario run, or data size limit for document `12` has been exceeded. |
| `agentools.precondition.task_input_required_while_applying` | `precondition` | `LOP-14` | The task requires input from an action that has already requested an external effect. |
| `agentools.budget.baggage_limit_exceeded` | `budget` | `AOB-31` | Indicates whether the number of elements or the total size of baggage exceeds the limit. |
| `agentools.validation.canonicalization_failed` | `validation` | `AOB-36`, `AOB-37` | The canonicalization input results in `NaN`, infinity, or duplicate keys. |
| `agentools.conflict.idempotency_lost_lease` | `conflict` | `HRD-16`, `IDE-14` | CAS complete/fail did not return the lease |
| `agentools.precondition.idempotency_ambiguous_effect` | `precondition` | `HRD-18` | Ambiguous external effect after takeover |
| `agentools.precondition.idempotency_capability_unknown` | `precondition` | `HRD-17` | High-risk tool without idempotency capability |
| `agentools.conflict.event_id_collision` | `conflict` | `HRD-22` | Same `event_id`, different hash |
| `agentools.conflict.event_batch_partial_overlap` | `conflict` | `HRD-22` | partial overlap of batch |
| `agentools.validation.event_batch_empty` | `validation` | `HRD-22` | empty batch |
| `agentools.validation.event_batch_limit` | `validation` | `HRD-22` | batch > 64 |
| `agentools.validation.event_id_duplicate_in_batch` | `validation` | `HRD-22` | Duplicate ID in Batch |
| `agentools.validation.event_id_seq_derived` | `validation` | `HRD-22` | seq-derived event_id |
| `agentools.validation.event_stream_identity` | `validation` | `HRD-21` | Missing tenant/action |
| `agentools.validation.audit_forbidden_field` | `validation` | `HRD-24` | audit deny-list |
| `agentools.validation.metric_label_forbidden` | `validation` | `HRD-24` | metric label deny-list |
| `agentools.budget.event_page_limit` | `budget` | `HRD-23` | Limit: between [1, 1000] |
| `agentools.validation.confirmation_token_invalid` | `validation` | `HRD-9` | malformed token |
| `agentools.precondition.confirmation_record_missing` | `precondition` | `HRD-4` | record missing |
| `agentools.permission.confirmation_context_mismatch` | `permission` | `HRD-12` | tenant/context mismatch |
| `agentools.permission.confirmation_policy_denied` | `permission` | `HRD-4` | policy denied |
| `agentools.precondition.confirmation_policy_changed` | `precondition` | `HRD-4` | policy changed |
| `agentools.permission.confirmation_approval_missing` | `permission` | `HRD-4` | approval missing |
| `agentools.precondition.confirmation_approval_stale` | `precondition` | `HRD-4` | approval stale |
| `agentools.precondition.confirmation_approval_mismatch` | `precondition` | `HRD-4` | approval tuple mismatch |
| `agentools.permission.confirmation_quorum_insufficient` | `permission` | `HRD-4` | quorum insufficient |
| `agentools.permission.confirmation_separation_violation` | `permission` | `HRD-4` | separation violation |
| `agentools.permission.confirmation_authorization_denied` | `permission` | `HRD-5` | authorization denied |
| `agentools.permission.confirmation_token_key_denied` | `permission` | `HRD-12` | signing key denied |
| `agentools.permission.confirmation_token_binding_mismatch` | `permission` | `HRD-12` | token binding mismatch |
| `agentools.precondition.confirmation_token_not_yet_valid` | `precondition` | `HRD-12` | nbf in future |
| `agentools.conflict.confirmation_token_collision` | `conflict` | `HRD-10` | token digest collision |

**IDE-32 (MUST NOT, L1).** Implementations MUST NOT replace a revision code with a more general one or
combine distinct codes. The four commit failures in `CNF-18` through `CNF-21` have four codes (`CNF-22`). An
access token for another recipient (`SEC-3`) has its own permission code, distinct from
`confirmation_principal_mismatch`. The `descriptor_drift` failure remains distinct from authorization and
validation failures (`TLP-23`).

**IDE-33 (MUST, L1).** Each error category MUST map to a step failure class (`SCN-6`) according to the table
below. The table MUST be the sole mapping.

| `category` | Step Failure Class | `retryable` (default) | Reason |
|:--|:--|:--|:--|
| `validation` | semantic | `false` | Arguments failed schema validation or domain rule; repeating with the same input is pointless |
| `permission` | semantic | `false` | No permission; does not grant them again |
| `not_found` | semantic | `false` | Link to the missing entity; the caller re-queries |
| `precondition` | semantic | `false` | The condition prevents the action; the action can only be repeated after the condition changes. |
| `conflict` | technical | `true` | race or version conflict; resuming after a pause may resolve the conflict |
| `unavailable` | technical | `true` | Counterparty did not respond in a timely manner; retry with a delay is implied |
| `budget` | technical | `false` | The budget or limit has been exhausted; repeating it does not restore it. |
| `internal` | technical | `false` | unexpected runtime failure; requires intervention |

**IDE-34 (MUST, L1).** Core categories MUST retain their meaning as a vocabulary of domain-level tool
failures. A category without a revision code can have a domain consumer (`IDE-31`, `OVR-5`). A category with
neither a revision code nor a domain consumer MUST be removed under section 8.

## 7. Enumerated Types

**IDE-35 (MUST, L1).** Enumerations that products extend MUST be open. This covers event kinds, error
categories and codes, audit event kinds and side-effect classes. Define each in a single `$defs` node as a
`oneOf` with core `const` branches and a product-prefix pattern branch.

**IDE-36 (MUST NOT, L1).** The extension branch MUST NOT accept any core value of the same enumeration. A
value matching two `oneOf` branches fails schema validation.

**IDE-37 (MUST, L1).** The schema MUST exclude the core namespace from the extension branch using `not` with
a pattern for that namespace. Negative lookahead inside the pattern lacks portable behavior across the
supported regex engines.

**IDE-38 (MUST NOT, L1).** Revision authors MUST NOT require coverage of product-specific values for
conformance. Required coverage includes core values and a deliberately unknown value.

## 8. Must-ignore

**IDE-39 (MUST, L1).** A recipient encountering an unknown open-enumeration value or unknown key under
`dev.agentools/` MUST ignore its meaning and continue processing the message without parsing or interpreting
that member.

**IDE-40 (MUST NOT, L1).** Recipients MUST NOT reject a message, journal entry or descriptor because of an
unknown open-enumeration value or unknown key under the revision prefix.

**IDE-41 (MUST, L1).** Recipients MUST preserve the entire original message, including unknown members.
Replaying a result (`IDE-12`), reading the journal or exporting a record retains those members in their
original positions with their original values. The canonical forms of input and output are byte-identical
(`AOB-42`).

**IDE-42 (MUST NOT, L1).** Recipients MUST NOT reconstruct a persisted message from the fields they
recognize. Such reconstruction silently loses unknown fields.

**IDE-43 (MUST NOT, L1).** Must-ignore MUST NOT override a rule requiring rejection or conservative
treatment. An unknown side-effect class requires a gate (`OVR-19`, `TLP-13`). An unknown result
discriminator ends the call with a typed error (`CLR-18`). An unknown task status leaves the action state
intact (`LOP-12`). Preserving a value gives no authority to act on it.

The application rules `IDE-39`...`IDE-43` in the revision are listed informatively: unknown event type
(`ALC-9`), unknown audit event type (`AOB-8`), unknown extension announcement record and unknown extension
identifier (`EXT-16`), unknown side effect class value (`TLP-13`), unknown gate resolution
(`04_confirmation.md` section), unknown result type attribute (`CLR-18`), and unknown task status
(`LOP-12`). The list is compiled for navigation; the rules of the owning sections are responsible for the
norms.

## 9. Value Lifecycle

**IDE-44 (MUST, L2, Not testable: v1 deprecates no core value, so the stage becomes observable only in the first revision that deprecates one).** The owning schema MUST represent the stage of each core open-enumeration value (`Active`, `Deprecated`, `Removed`). A deprecated `const` stays in the enumeration with the `deprecated` keyword throughout the `OVR-24` window. This rule is level L2, because a complete L1 implementation need never encounter a deprecated value in these extensible enumerations.

**IDE-45 (MUST, L2, Not testable: as in IDE-44, v1 has no deprecated core value whose behavior can be observed).** A recipient MUST accept a deprecated value like an active one and MUST NOT downgrade its behavior by treating it as unknown, rejecting it or returning a warning in place of a result. This rule is level L2, because it applies to the enumerations in `IDE-44`.

**IDE-46 (MUST NOT, L2, Not testable: as in IDE-44, the corpus has no deprecated core value against which to check producer use).** Producers MUST NOT use deprecated values in new records. The window supports reading older records and peers that have yet to migrate. This rule is level L2, because it applies to producers of those extensible enumerations.

**IDE-47 (MUST, L2, Not testable: as in IDE-44, v1 has no core value removed after a deprecation window for the closed schema to reject).** After the window, the closed schema (`schema/authoring/`) MUST reject a removed value, while a wire recipient MUST apply must-ignore (`IDE-39`). This rule is level L2, because the distinction becomes observable at the same level as the value's stage.

**IDE-48 (MUST NOT, L2, Not testable: this addresses a future revision author removing a core value, and v1 neither removes nor deprecates a core value).** Revision authors MUST NOT remove a core value until the corpus contains both window-boundary vectors specified in `OVR-24`. This rule is level L2, because the revision linter verifies the corpus obligation.

## 10. Schemas and Examples

`schema/idempotency.json` defines the deduplication record and contains the key format, argument fingerprint
format, and a closed enumeration of record states. `schema/error.json` defines the execution error object
and contains enumerations of codes and categories. Derived closed variants reside in `schema/authoring/` and
are generated by `tools/close_schema.py`.

Example 1: A deduplication entry in the `duplicate_completed` state: a retry with this key returns the
previously saved result without re-execution (`IDE-12`).

```json
// example: idempotency.json
{
  "key": "at1:9c1f4b7e2d",
  "state": "duplicate_completed",
  "action_id": "act-7f31",
  "tool_name": "fina_payment_send",
  "args_fingerprint": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c",
  "stored_result_digest": "sha-256:7e6d5c4b3a2f1e0d9c8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f3e2d1c0b9a8f7e6d",
  "stored_result": {
    "payment_id": "pay-5521",
    "state": "sent"
  },
  "created_at": "2026-09-03T09:15:01.118Z",
  "expires_at": "2026-09-10T09:15:01.118Z"
}
```

Example 2 – Time conflict: The same key is already in use, the response is returned immediately, and we
retry later (`IDE-14`, `IDE-15`).

```json
// example: error.json
{
  "code": "agentools.conflict.idempotency_in_flight",
  "category": "conflict",
  "retryable": true,
  "title": "Work for this idempotency key is already in progress",
  "detail": "Retry later with the same key. The contract does not wait for the concurrent request to finish.",
  "context": {
    "idempotency_key": "at1:9c1f4b7e2d"
  }
}
```

Example 3 – Error in executing the domain contour: the code belongs to the product space, not the revision
space, and carries the correct call format for self-correction (`IDE-23`, `IDE-29`, `IDE-35`).

```json
// example: error.json
{
  "code": "fina.validation.period_closed",
  "category": "validation",
  "retryable": false,
  "title": "The accounting period is closed",
  "detail": "Choose a date in an open period. Entries cannot be posted to a closed period.",
  "context": {
    "field": "posted_at",
    "earliest_open": "2026-09-01"
  },
  "example_of_valid_call": {
    "arguments": {
      "counterparty_id": "cp-3391",
      "amount_minor": 1450000,
      "posted_at": "2026-09-03"
    }
  }
}
```

Example 4 – Failure due to expired token: One of the four distinguishable failures `CNF-18`…`CNF-21` results
in an execution error, rather than a protocol error (`CNF-19`, `IDE-24`, `IDE-32`).

```json
// example: error.json
{
  "code": "agentools.precondition.confirmation_expired",
  "category": "precondition",
  "retryable": false,
  "title": "The proposal decision deadline has passed",
  "detail": "Prepare a new proposal and present its new token. The expired token is spent.",
  "context": {
    "proposal_id": "prp-4c8d-1",
    "expires_at": "2026-09-11T09:41:19.204Z"
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §D1 (client key and argument hash – two separate fields) | IDE-1, IDE-2, IDE-3, IDE-4, IDE-5, IDE-6, IDE-7, IDE-8, IDE-9 |
| §D2 (three deduplication record states, without the fourth) | IDE-10, IDE-11, IDE-12, IDE-13, IDE-14, IDE-15, IDE-16 |
| §D3 (two independent timers) | IDE-18, IDE-19, IDE-20, IDE-21 |
| §D4 (Canonicalization – JCS; this document references, but does not redefine) | IDE-6, IDE-17, IDE-41 |
| §E1 (Two-level error model, string codes) | IDE-22, IDE-23, IDE-24, IDE-25, IDE-26, IDE-27, IDE-28, IDE-29, IDE-30, IDE-31, IDE-32, IDE-33 |
| §E2 (Use of open enumerations instead of closed ones) | IDE-35, IDE-36, IDE-37, IDE-38 |
| §E3 (must-ignore – implemented by us) | IDE-39, IDE-40, IDE-41, IDE-42, IDE-43 |
| §E6 (extension point only for the consumer) | IDE-31, IDE-34 |
| §E7 (Lifecycle of values: Active → Deprecated → Removed) | IDE-44, IDE-45, IDE-46, IDE-47, IDE-48 |

# 12 — Hardening semantics: P2–P5 successor delta

> Revision `v1`. Document `09` defines error codes. Executable examples live in `fixtures/v1/hardening/` and
> `fixtures/v1/resources/`.

## Decision coverage DR-01

| Decision | Coverage |
|:--|:--|
| D7 confirmation security | `HRD-1`…`HRD-8` |
| D8 token replay | `HRD-9`…`HRD-14` |
| D9 lease/fencing | `HRD-15`…`HRD-20` |
| D10 EventStore/audit | `HRD-21`…`HRD-28` |

## 1. Confirmation boundary (P2)

**HRD-1 (MUST, L1).** The supported confirmation boundary MUST be `ConfirmationService`. The `prepare`
method MUST accept only the action identifier, tool name, actual arguments and preview. The `commit` method
MUST accept only the opaque token and actual arguments. Trusted constructor ports MUST supply actor, time,
descriptor, context, policy, approval evidence and authorization.

**HRD-2 (MUST NOT, L1).** Implementations MUST NOT allow caller input to weaken policy or approval on the
`prepare` or `commit` path. Any attempt to inject those inputs MUST fail before an external effect (cases
`CNF-SAFE-*` and `CNF-ADV-*`).

**HRD-3 (MUST, L1).** Commit MUST check token integrity and the record, compare tenant, proposal, arguments
and descriptor, evaluate current policy, verify journal-backed approval, require explicit authorization,
then reach the legacy presentation boundary, in that order. Structural failures MUST precede presentation.

**HRD-4 (MUST, L1).** A missing record, policy, descriptor, actor or required proof MUST result in denial
with the corresponding code from document `09`, such as `agentools.precondition.confirmation_record_missing`
or `agentools.permission.confirmation_policy_denied`.

**HRD-5 (MUST NOT, L1).** An unknown authorization decision, unhandled exception or empty allow MUST NOT
grant permission (`HRD-3`, cases `CNF-ADV-*`).

Under `HRD-3`, the complete tool arguments object, including `_meta` and `confirmation_token`, MUST fit
within `tool.max_arguments_bytes` **262144**. Measure its JCS representation in UTF-8 bytes before token
consumption, lease acquisition or handler invocation. The exclusions in `IDE-6` and `IDE-7` apply only when
computing the argument fingerprint.

## 2. Token envelope and durable consumption (P3)

**HRD-9 (MUST, L1).** Confirmation tokens MUST use the bounded `at1` codec without an unsigned JOSE header.
Extra segments and missing or unknown prefixes MUST be rejected as malformed with
`agentools.validation.confirmation_token_invalid`.

**HRD-10 (MUST, L1).** Token consumption MUST be atomic through `ConfirmationTokenStore`. A process-local
spent set MUST NOT be the sole mechanism on the supported path.

**HRD-11 (MUST, L1).** Reusing a consumed token MUST return
`agentools.precondition.confirmation_token_spent` before any external effect.

**HRD-12 (MUST, L1).** A mismatch in the binding tuple (tenant, proposal, arguments, principal, expiry, key
ID) MUST deny the call with the applicable permission or precondition code in document `09`.

## 3. Lease/fencing idempotency (P4)

**HRD-15 (MUST, L1).** Production idempotency MUST fence acquire, heartbeat, complete and fail with a lease
token. The production interface MUST NOT retain an unfenced `complete(request)` after cutover.

**HRD-16 (MUST, L1).** An empty `RETURNING` result from compare-and-set complete or fail MUST be treated as
a lost lease. The effect MUST NOT be executed (`agentools.conflict.idempotency_lost_lease`).

**HRD-17 (MUST, L1).** The `IdempotencyCoordinator` MUST apply `ToolIdempotencyCapability` before and after
acquire. A high-risk tool with `unknown` capability MUST be denied before acquire
(`agentools.precondition.idempotency_capability_unknown`).

**HRD-18 (MUST, L1).** A takeover for `read_before_write` without a probe MUST NOT automatically invoke the
tool again. An ambiguous external effect MUST call `fail(lease, ambiguous)`
(`agentools.precondition.idempotency_ambiguous_effect`).

Under `HRD-17`, the tool result (value object or complete error object) MUST fit within
`tool.max_result_bytes` **1048576** JCS UTF-8 bytes. For a completed MCP call, measure the object containing
`content` and, when present, `structuredContent`. An oversized result after an external effect becomes a
terminal error. The coordinator stores the error under the original key and replays it on retry. The same
rule applies to a result retrieved by a probe.

## 4. EventStore, audit and observability (P5)

**HRD-21 (MUST, L1).** The supported journal port MUST be `EventStore.append/load`. Callers MUST NOT supply
`seq` or `global_position`. An append interface accepting both uncommitted events and caller-assigned
sequence numbers is prohibited.

**HRD-22 (MUST, L1).** Append MUST classify the batch before INSERT under the journal append contract,
distinguishing collision, partial overlap, version conflict and validation with the codes from document
`09`.

Under `HRD-22`, each batch member MUST fit within `event_store.max_event_bytes` **2097152** JCS UTF-8 bytes.
Measure the complete content-hash envelope, including `actor`, `tenant_id`, `action_id` and optional
`epoch`. If any member exceeds the limit, reject the whole batch before writing.

**HRD-23 (MUST, L1).** Pagination MUST use keyset cursors. `OFFSET` is prohibited. A limit outside [1,1000]
MUST return `agentools.budget.event_page_limit`.

**HRD-24 (MUST, L1).** The audit and metric deny-lists MUST be checked before persistence. A forbidden field
yields `agentools.validation.audit_forbidden_field` and a forbidden label yields
`agentools.validation.metric_label_forbidden`.

For `HRD-24`, a top-level audit payload field ending in `_id` or `_digest` MUST contain 1 to 128 ASCII
letters, digits, periods, underscores, colons or hyphens. Reject other values with
`agentools.validation.audit_forbidden_field` before persistence or export.

Under `HRD-24`, every audit field name and every string value MUST fit within `audit.max_field_bytes`
**1024** UTF-8 bytes of the decoded string before storage or export. The exact identifier lengths for
`trace` still apply.

All four limits are inclusive. Exceeding one returns `agentools.budget.limit_exceeded`, `category=budget`,
`retryable=false`. The `context` object gives `limit_name`, `limit_value` and the actual byte length in
`observed`.

**HRD-25 (MUST, L1).** On a hash or `spec_rev` mismatch, `ActionSnapshot` restore MUST discard the snapshot
and fold the journal. A snapshot MUST NOT truncate the journal.

## 5. Compatibility with `v1`

**HRD-28 (MUST, L1).** A `v1` implementation MUST implement the `HRD-*` rules and the error codes in
document `09`.

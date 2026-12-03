# 04 — Confirmation: Gate policy, proposal, token, decisions, audit of decisions

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> conformance levels, and the unified `side_effect` model are defined in `00_overview.md`; the descriptor
> format and `descriptor_digest` are defined in `02_tool-contract-profile.md`; the states of action and the
> transition table are defined in `03_action-lifecycle.md`. Key words for normative purposes are defined
> according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document specifies the **"gate before recording"**: how it is determined whether it is needed, how it is
structured, and how the proposal presented to the user relates to what will be executed, and what remains in
the audit after the decision. This is the central product requirement of the revision and the largest part
that is missing from the protocol.

The application token is not a parallel mechanism: the protocol itself mandates that for the state
experiencing a call boundary, "explicit, server-minted handles are passed as ordinary tool arguments," and
the confirmation token takes precisely this form. The gate, on the other hand, is not expressed through a
refinement mechanism: the refinement exists within a single logical call and does not survive a restart,
while the confirmation remains active for hours or even days.
RAG: 2026-07-26 — R-11 §§7, 9. None of the six agent frameworks reviewed provided native protection
against argument changes between preview and commit. Stripe provided a related key-reuse check. The
review found no documented decision timeout, dual control or normative decision audit taxonomy in those
frameworks. LangGraph described waiting indefinitely.

The default document level is `L1` (`00_overview.md` §4). The declared deviation is exactly one: dual
control — `L3`. The schemas for the document are `schema/confirmation.json` and
`schema/decision-audit.json`.

---

## 1. Document Boundaries

The document covers the gate policy, proposal, token, decisions, waiting time, dual control, and solution
audit. It **does not** specify: error codes and their format (document `09`), the state of operation and
transitions between them (document `03` – only references to markers), clarifications and their binding
(document `05`), or the implementation of the token signature (SDK phases), or the consumer-contour access
rights model (outside the scope of this revision).

**CNF-1 (MUST NOT, L1).** An implementation MUST NOT implement confirmation through clarification.
Clarification does not survive a restart, and the protocol guarantees neither its round count nor durable
request state. A confirmation may wait for a day. Document `05` distinguishes the two primitives.

## 2. Policy Layer: Is a Gate Required?

This section addresses a single question: **Does confirmation require?** It does not deal with the mechanics
of the gate: the rule in this section refers to the Protocol Layer only through a direct reference to the
marker.

**CNF-2 (MUST, L1).** The policy MUST take the tool's `side_effect` class and declared `confirmation` policy
as inputs (`02_tool-contract-profile.md`, `TLP-12`, `TLP-14`). Derive the default gate from the table in
`00_overview.md` §6. Descriptor annotations are not additional policy inputs (`02_tool-contract-profile.md`,
`TLP-11`).

**CNF-3 (MUST, L1).** The policy MUST return exactly one of `deny`, `ask` or `allow`. This is a closed
enumeration. Adding a verdict is a breaking change requiring a new dated revision and the `00_overview.md`
`OVR-24` deprecation window.

**CNF-4 (MUST, L1).** Where multiple rules apply, the policy MUST use precedence `deny` → `ask` → `allow`.
Denial wins over asking, and asking wins over allowing. Declaration order and textual specificity MUST NOT
influence the verdict.

**CNF-5 (MUST, L1).** The policy MUST apply `CNF-4` to the combined verdicts from all applicable scopes:
domain, tenant, user and tool. A nearer scope cannot override a broader `deny`.

**CNF-6 (MUST NOT, L1).** Policy MUST NOT weaken the gate required by effect class. It can strengthen it
(`00_overview.md`, `OVR-20`). No policy or scope can remove the gate for `irreversible`.

**CNF-7 (MUST, L1).** With no applicable rule, the policy MUST derive its verdict from the effect class. An
empty policy does not grant blanket `allow`.

**CNF-8 (MUST NOT, L1).** An implementation MUST NOT move gate mechanics into the Policy Layer. Preview
contents, token properties, the decision set and audit representation belong to the gate. Keeping them
separate prevents implementations from diverging.

## 3. Protocol Layer: Preparation, Preview, and Application

**CNF-9 (MUST, L1).** Preparation and commit MUST use one tool name, with the phase selected by a call
argument. A separate commit tool would duplicate catalog entries, policy and permission declarations.

**CNF-10 (MUST, L1).** Preparation MUST be deterministic and MUST NOT apply the effect. It computes a
preview and records the proposal. Journal any nondeterministic inputs used during preparation
(`03_action-lifecycle.md`, `ALC-17`) so the preview can be reproduced.

**CNF-11 (MUST, L1).** The proposal preview MUST list changes with each affected entity and its identifier,
give exact quantities as integers in minor units (`02_tool-contract-profile.md`, `TLP-32`), list warnings,
and include the proposal identifier and version. A free-form summary cannot replace the change list shown to
the user.

**CNF-12 (MUST, L1).** Commit MUST execute precisely the changes described by the preview for the proposal
bound to the presented token. A discrepancy MUST cause a refusal. The approved and executed changes must
agree.

**CNF-13 (MUST NOT, L1).** An implementation MUST NOT derive the need for a confirmation gate again from
commit arguments. Policy determines the requirement during preparation and the proposal records it. Recheck
permissions at commit (`CNF-35`).

## 4. Confirmation Token

**CNF-14 (MUST, L1).** The token MUST be opaque to the caller and model. This revision provides no
caller-visible structure. Callers must not parse it. They can observe its presence and the outcome of
presenting it.

**CNF-15 (MUST, L1).** The token MUST resist forgery and MUST cover `action_id`, the `principal` permitted
to commit, `tool_name`, `descriptor_digest`, `args_fingerprint`, `expires_at` and `proposal_version`. The
runtime chooses the protection algorithm. The revision specifies observable properties and distinct refusals
in `CNF-18`…`CNF-21`.

**CNF-16 (MUST, L1).** A token MUST be single-use. A successful commit MUST consume it. A later presentation
of the same token MUST be refused (`CNF-20`) without applying the effect again.

**CNF-17 (MUST NOT, L1).** An implementation MUST NOT carry a token anywhere except an ordinary tool-call
argument. Message metadata, transport headers and connection state are prohibited as token carriers. The
protocol prescribes arguments for state that spans calls.

**CNF-18 (MUST, L1).** Commit MUST reject a token whose `args_fingerprint` differs from the fingerprint of
the presented arguments. Substitution after preview MUST be refused even if the new arguments appear safer.

**CNF-19 (MUST, L1).** Commit MUST reject an expired token and MUST return a tool execution error for that
refusal. This lets the model prepare a fresh proposal and present it to the user.

**CNF-20 (MUST, L1).** Commit MUST reject a token presented a second time, including after the counterparty
refused the first presentation. Presentation consumes the token regardless of the eventual outcome.

**CNF-21 (MUST, L1).** Commit MUST reject a token presented by a principal other than the one it binds. In
dual control (`CNF-32`), the token binds the principal authorized to commit and the same check applies.

**CNF-22 (MUST, L1).** Each of `CNF-18`, `CNF-19`, `CNF-20` and `CNF-21` MUST return a distinct error code
defined in document `09`. Substituting another refusal or a generic code would make argument substitution
indistinguishable from ordinary expiry.

**CNF-23 (MUST, L1).** Commit MUST compare the token-bound `descriptor_digest` with the current tool
descriptor digest. A mismatch produces the separate descriptor-drift error class
(`02_tool-contract-profile.md`, `TLP-22`). It is distinct from the four token refusals above because the
tool itself changed.

## 5. Proposal Versions and Decisions

**CNF-24 (MUST, L1).** The proposal MUST be the gate's versioned unit, carrying `proposal_id` and
`proposal_version`. The version belongs to the proposal. An action MAY have multiple proposals during its
lifetime, each with its own token.

**CNF-25 (MUST, L1).** A gate decision MUST use `approve`, `reject`, `revoke` or `expire`. The enumeration
is open as defined in document `09`. The receiver MUST treat an unknown decision as non-authorizing.
Must-ignore cannot weaken the gate.

**CNF-26 (MUST NOT, L1).** Editing arguments MUST create a new proposal with a new token and preview. The
previous proposal MUST become `superseded` (`SUPERSEDED` in `DR-01` §B3). Editing is not a gate decision. An
in-place edit would violate `CNF-12`.

**CNF-27 (MUST, L1).** The proposal state MUST be one of the closed set `pending`, `approved`, `rejected`,
`revoked`, `expired` and `superseded`. Document `03`, `ALC-11` and its transition table define the separate
action states and transitions.

**CNF-28 (MUST NOT, L1).** The implementation MUST NOT change a recorded proposal's arguments, preview or
deadline. A change creates a new proposal under `CNF-26`.

## 6. Decision Deadline

**CNF-29 (MUST, L1).** A proposal MUST include the decision deadline in `expires_at`. A proposal without a
deadline is invalid. The revision does not permit indefinite waiting.

**CNF-30 (MUST, L1).** Expiry MUST take the action to the terminal expiry state through `ALC-T14` in
document `03`. The implementation MUST record the `expire` decision in `confirmation_resolved`. No separate
expiry event kind is defined.

**CNF-31 (MUST, L1).** The decision timeout MUST be configurable by side-effect class and MUST NOT be an
implementation constant. The decision timeout and commit deduplication period (document `09`) are separate
timers and MUST NOT be derived from one another.

## 7. Dual control

**CNF-32 (MAY, L3).** For an `irreversible` effect, an implementation MAY enable dual control. This is level
`L3`, because it strengthens the procedure without being required for core interoperability or by a core
vector.

**CNF-33 (MUST, L3).** With dual control enabled, the principal who initiates preparation and the principal
permitted to commit MUST differ. The runtime MUST enforce this when admitting a commit. This is level `L3`,
because it applies only when dual control is enabled (`CNF-32`).

**CNF-34 (MUST NOT, L3).** An implementation MUST NOT establish dual control from different roles alone.
Compare principal identifiers. Different roles held by the same person do not supply a second approver. This
is level `L3`, because it refines the check in `CNF-33`.

## 8. Reauthorization at Commit

**CNF-35 (MUST, L1).** The implementation MUST independently check the principal's permissions at
preparation and again at commit. Permission may be revoked during the interval between checks.

**CNF-36 (MUST NOT, L1).** The implementation MUST NOT treat a proposal, preview or token as authorization
and MUST NOT cache any of them as an authorization grant. The token binds what was approved. Current
authority to execute still requires a check.

## 9. Decision Audit

**CNF-37 (MUST, L1).** A gate decision MUST produce a decision audit record with `proposal_id`, `token`,
`decision`, `actor_id`, `actor_role`, `decided_at`, `reason`, `args_hash_at_decision` and
`args_hash_at_commit`. An implementation MAY add fields and MUST NOT omit any listed field.

**CNF-38 (MUST, L1).** The `args_hash_at_decision` and `args_hash_at_commit` values MUST use the same
`args_fingerprint` computation (document `09`) at decision time and commit time respectively. Commit
admission MUST require equality. A mismatch MUST produce the `CNF-18` refusal. There is only one argument
comparison algorithm.

**CNF-39 (MUST, L1).** The implementation MUST populate `args_hash_at_commit` only for an `approve` decision
that reaches commit. An absent value is the required representation for `reject`, `revoke` and `expire`.

**CNF-40 (MUST, L1).** The decision audit record MUST be the body of the action journal's
`confirmation_resolved` event. The envelope is defined by `ALC-5` and the adjacent effect event by
`03_action-lifecycle.md` `ALC-24`. Human approval has one authoritative record.

**CNF-41 (MUST NOT, L1).** An implementation MUST NOT maintain a second source of truth for approval in a
decision table, UI cache or domain entity. Read projections are permitted. The action journal remains
authoritative (`03_action-lifecycle.md`, `ALC-1`).

## 10. Schemas and Examples

`schema/confirmation.json` defines the proposal, including a preview, and contains private enumerations for
the proposal's status and policy decision. `schema/decision-audit.json` defines the audit record for the
decision and contains an open enumeration of decisions – both enumerations reside in the single `$defs` node
and are linked together. The derived private variants are located in `schema/authoring/` and are generated
by `tools/close_schema.py`.

Example 1 – A proposal recorded during the preparation phase: the policy decision regarding the effect
(`CNF-6`) has been tightened, the preview carries the exact integer value in minor units (`CNF-11`), and the
waiting period is defined (`CNF-29`).

```json
// example: confirmation.json
{
  "proposal_id": "prop-7f31-1",
  "proposal_version": 1,
  "action_id": "act-7f31",
  "tool_name": "fina_payment_send",
  "state": "pending",
  "expires_at": "2026-09-05T09:14:22Z",
  "args_fingerprint": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c",
  "descriptor_digest": "sha-256:1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90a",
  "policy": {
    "effect": "ask",
    "source_scope": "tenant",
    "hardened": true
  },
  "preview": {
    "summary": "Send a payment order to the counterparty Romashka LLC",
    "changes": [
      {
        "entity": "payment",
        "entity_id": "pay-draft-118",
        "field": "amount_minor",
        "after": 1450000
      }
    ],
    "warnings": [
      "This payment is irreversible. The system cannot recall it."
    ]
  }
}
```

The block below is **informative**, not normative (`00_overview.md` `OVR-18`): the call arguments schema is
not published because its form is defined by the `inputSchema` of a specific tool. It illustrates the
application phase: the token is passed as a regular argument (`CNF-17`).

```json
{
  "phase": "commit",
  "confirmation_token": "at1.eyJ2IjoxfQ.Zm9vYmFy",
  "counterparty_id": "cp-3391",
  "amount_minor": 1450000,
  "purpose": "Payment for invoice 118 dated 2026-09-01"
}
```

Example 2 – Audit record for the `approve` decision, which reached the point of implementation: the hashes
of the arguments at the time of the decision and at the time of implementation match, so the implementation
is approved (`CNF-38`).

```json
// example: decision-audit.json
{
  "proposal_id": "prop-7f31-1",
  "token": "at1.eyJ2IjoxfQ.Zm9vYmFy",
  "decision": "approve",
  "actor_id": "u-2087",
  "actor_role": "finance_approver",
  "decided_at": "2026-09-03T10:02:41Z",
  "reason": "Invoice checked against the contract and acceptance certificate",
  "args_hash_at_decision": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c",
  "args_hash_at_commit": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c"
}
```

Example 3: The same record when arguments are swapped between the preview and application:
`args_hash_at_commit` differs from `args_hash_at_decision`, so the application was rejected due to `CNF-18`,
and the invariant `CNF-38` was recorded as not met in the audit.

```json
// example: decision-audit.json
{
  "proposal_id": "prop-7f31-1",
  "token": "at1.eyJ2IjoxfQ.Zm9vYmFy",
  "decision": "approve",
  "actor_id": "u-2087",
  "actor_role": "finance_approver",
  "decided_at": "2026-09-03T10:02:41Z",
  "reason": "Invoice checked against the contract and acceptance certificate",
  "args_hash_at_decision": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c",
  "args_hash_at_commit": "sha-256:99e8d7c6b5a4938271605f4e3d2c1b0a99e8d7c6b5a4938271605f4e3d2c1b0a"
}
```

Example 4 – A proposal replaced by argument modification: The original proposal was marked as `superseded`,
while the new one received a new version and its own token (`CNF-26`).

```json
// example: confirmation.json
{
  "proposal_id": "prop-7f31-1",
  "proposal_version": 1,
  "action_id": "act-7f31",
  "tool_name": "fina_payment_send",
  "state": "superseded",
  "expires_at": "2026-09-05T09:14:22Z",
  "args_fingerprint": "sha-256:4d1a9f0c8b7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c4b3a29180f7e6d5c",
  "descriptor_digest": "sha-256:1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90a",
  "superseded_by": "prop-7f31-2",
  "preview": {
    "summary": "Send a payment order to the counterparty Romashka LLC",
    "changes": [
      {
        "entity": "payment",
        "entity_id": "pay-draft-118",
        "field": "amount_minor",
        "after": 1450000
      }
    ]
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §B1 (two-phase — standard gate model; MRTR is not a member) | CNF-1, CNF-9, CNF-10 |
| §B2 (confirmation token – a self-contained, signed handle) | CNF-14, CNF-15, CNF-16, CNF-17, CNF-18, CNF-19, CNF-20, CNF-21, CNF-22, CNF-23 |
| §B3 (A modification creates a new proposal that supersedes the previous one) | CNF-24, CNF-25, CNF-26, CNF-27, CNF-28 |
| §B4 (required field - waiting period) | CNF-29, CNF-30, CNF-31 |
| §B5 (dual control for irreversible actions) | CNF-32, CNF-33, CNF-34 |
| §B6 (Policy Layer is separated from Protocol Layer) | CNF-2, CNF-3, CNF-4, CNF-5, CNF-6, CNF-7, CNF-8, CNF-13 |
| §B8 (re-authentication on the application) | CNF-35, CNF-36 |
| §I4 (Mandatory audit scheme for the solution) | CNF-37, CNF-38, CNF-39, CNF-40, CNF-41 |
| "Show, don't tell" invariant (preview composition) | CNF-11, CNF-12 |

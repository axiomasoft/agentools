# 00 — Overview: Revision Conventions, Glossary, and Compliance Levels

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md` (specification commit +
> bytes of `schema.json`). Key words according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

This overview defines the scope and conventions for revision v1, its rule identifiers, conformance levels,
schema conventions, side-effect classes, versioning, glossary and boundaries. Sections 2–4 specify the
form and level of each rule.

The `v1` revision has no predecessor and no migration path.

---

## 1. Purpose and Scope of Revision

AgenTools specifies how an agent turns a user’s intent into domain tool calls, requests clarification,
presents proposed writes for confirmation and records the outcome. Its PHP and Dart implementations share
one contract and one conformance corpus on top of the Model Context Protocol.

From this, three overarching principles of revision (`DR-01` §0) are derived, which are expressed
normatively below: one rule = one prevented discrepancy between two implementations; where the protocol
already specifies a form, revision does not create a parallel; extensibility is provided by a mechanism,
rather than by a fixed number of predefined fields.

**OVR-1 (MUST, L1).** An implementation claiming conformance to revision `v1` MUST implement its rules on
top of the MCP revision pinned in `spec/vendor/mcp/2026-07-28/`. This revision defines no conformance claim
for any other version of MCP.

**OVR-2 (MUST NOT, L1).** The revision author MUST NOT use the earlier MCP terms or mechanisms listed under
“Out of scope by design” outside that section's fenced block, either normatively or as compatibility
features. Exactly one such block is permitted in the revision, in this document, between the HTML comments
marking the permitted legacy vocabulary.

**OVR-3 (MUST NOT, L1).** The revision author MUST NOT prescribe behavior on which independent
implementations cannot diverge. Such decisions belong to the runtime. Each new rule identifies the specific
divergence it prevents.

**OVR-4 (MUST NOT, L1).** The revision author MUST NOT introduce a mechanism whose form the pinned MCP
revision already specifies. The rule references that mechanism and specifies only what MCP leaves open.

**OVR-5 (MUST NOT, L1).** The revision author MUST NOT introduce an extension point, including a field,
value, version or reserved range, without at least one actual consumer in the same revision.

## 2. Normative Keywords (RFC 2119)

**OVR-6 (MUST, L1).** The revision author MUST use the English keywords `MUST`, `MUST NOT`, `SHOULD`,
`SHOULD NOT` and `MAY` as defined in RFC 2119. Translations of these keywords have no normative force.

**OVR-7 (MUST, L1).** The revision author MUST express each requirement as a rule line of the form
`**<ID> (<WORD>, <Ln>).** <text>`, where `<WORD>` is an RFC 2119 keyword and `<Ln>` is the conformance
level. Prose outside rule lines is informative. If it conflicts with a rule line, the rule line takes
precedence.

The optional format `**<ID> (<WORD>, <LINE>, Not testable: <REASON>)**. <TEXT>` is used in exactly one case: a capability that is unavailable to the counterparty, making it impossible to execute the vector. The reason must be present in the same line and be included in the derived index of the `rules.json` file; there is no way to silently ignore the rule.

**OVR-8 (MUST, L1).** The revision author MUST write identifiers, field names, enumeration values and error
codes in English. Human-readable specification text, fixture titles and fixture descriptions are also
written in English. Localized payloads used as test inputs retain their original values.

**OVR-9 (MUST, L1).** The revision author MUST explicitly name the subject of each requirement, such as the
implementation, revision author, conformance runner or caller. The subject determines whether a vector
exercises SDK behavior or the revision linter checks an artifact.

## 3. Rule and Document Prefixes

Each revision document has its own marker prefix; the marker is stable within the revision and serves as an
address that other documents, test vectors (`spec_rule_ids`), and the derived index `rules.json` refer to.

| Document | Prefix | Subject |
|:--|:--|:--|
| `00_overview.md` | `OVR-` | Revision conventions, glossary, levels, boundaries |
| `01_extension-identity.md` | `EXT-` | Extension identity and negotiation |
| `02_tool-contract-profile.md` | `TLP-` | tool profile |
| `03_action-lifecycle.md` | `ALC-`, transitions `ALC-T<n>` | action lifecycle |
| `04_confirmation.md` | `CNF-` | Confirmation |
| `05_clarification-mrtr.md` | `CLR-` | Clarifications and MRTR |
| `06_scenarios.md` (+ `schema/expression.md`) | `SCN-` | Scenarios and expressions |
| `07_long-operations.md` | `LOP-` | Long-running operations |
| `08_audit-observability.md` | `AOB-` | Audit and Observability |
| `09_idempotency-errors.md` | `IDE-` | Idempotency and Errors |
| `10_security.md` | `SEC-` | Security |
| `11_conformance-harness.md` | `CFH-` | conformance harness |

**OVR-10 (MUST, L1).** The revision author MUST assign a rule identifier matching
`^(OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH|HRD)-T?[0-9]+$` with the prefix of its owning document.
Each identifier is unique within the revision.

**OVR-11 (MUST NOT, L1).** The revision author MUST NOT reuse a rule identifier. A change of meaning gets a
new identifier. A retired identifier stays retired.

## 4. L1/L2/L3 Compliance Levels

The levels allow for the implementation to claim maturity independently of its neighbors: The SDK can be
complete for the core and partial for scenarios, without losing interoperability. The levels are
**cumulative** – L2 includes L1, and L3 includes L2.

| Level | Name | Item | Threshold for Level-Specific Claim |
|:--|:--|:--|:--|
| **L1** | Core | Extension identity, tool profile, lifecycle, single-gate confirmation, idempotency and error model, canonicalization, security, harness contour | 100% of L1 vectors |
| **L2** | Scenario | All from L1, plus declarative scenarios and expressions, and long operations | 100% of L1 and at least 80% of L2 vectors |
| **L3** | Full | All features from L2, plus dual control, snapshot and log chain, argument origin tag, and complete audit taxonomy | No threshold is defined |

**OVR-12 (MUST, L1).** The revision author MUST assign **exactly one** of `L1`, `L2` and `L3` on the rule
line. That line is authoritative. Level summaries, external registries and index columns have no independent
normative force. The level in `rules.json` is derived from the rule line.

**OVR-13 (MUST, L1).** An implementation claiming a level MUST meet that level's threshold in the table
above. Thresholds are cumulative. An L3 claim MUST list every L3 vector that did not pass, even though L3
has no minimum pass threshold.

**OVR-14 (MUST, L1).** A rule inherits its document's level from the table below. If the level differs, the
revision author MUST give the reason in the rule paragraph using the form “level `<Ln>`, because …”.

| Document | Default Level | Declared Deviations |
|:--|:--|:--|
| `00_overview.md` | L1 | — |
| `01_extension-identity.md` | L1 | — |
| `02_tool-contract-profile.md` | L1 | Origin argument label — L3 |
| `03_action-lifecycle.md` | L1 | Snapshot and hash chain — L3 |
| `04_confirmation.md` | L1 | dual control — L3 |
| `05_clarification-mrtr.md` | L2 | — |
| `06_scenarios.md` | L2 | — |
| `07_long-operations.md` | L2 | — |
| `08_audit-observability.md` | L3 | Canonicalization of JCS — L1 (This depends on the idempotency key parity) |
| `09_idempotency-errors.md` | L1 | Value lifecycle — L2 |
| `10_security.md` | L1 | — |
| `11_conformance-harness.md` | L1 | — |

## 5. Standard Compliance and Schema Hygiene

Revision schemas – a contract on the **format** of the message; the rule lives in a single line. The
separation is strict: it closes four defects of a closed revision, where the `description` generalized the
rule, the enumeration materialized twice, the scheme required more prose, and cross-file links did not
resolve offline.

**OVR-15 (MUST NOT, L1).** The revision author MUST NOT include RFC 2119 keywords in a schema's
`description` and MUST NOT introduce a requirement there. Descriptions explain the shape of the data.
Requirements belong in the owning document's rule lines.

**OVR-16 (MUST, L1).** The revision author MUST define an enumeration used in multiple schema locations
exactly once under `$defs` and reference it with `$ref`. Even a byte-identical inline copy is prohibited.

**OVR-17 (MUST, L1).** Every schema `$ref` MUST resolve offline, within its file or by a relative reference
to an existing file in the revision. Network references and automatic network dereferencing are prohibited.

**OVR-18 (MUST, L1).** The revision author MUST identify a message example's schema with a
`// example: <schema file>` comment on the first line of its block. The example MUST satisfy the schema.
Each top-level key is declared and each `required` field is present. An example without a declared schema is
not normative.

## 6. Unified `side_effect` Model

The revision uses `side_effect` to determine whether the confirmation gate is required by default. Document
`04_confirmation.md` specifies prepare, preview, commit, tokens, decisions and decision auditing.

| `side_effect` | Meaning | Default confirmation gate |
|:--|:--|:--|
| `read` | Read-only | Not required |
| `draft` | Creates a draft record without publishing the effect | Not required |
| `write` | reversible operation record | required |
| `irreversible` | irreversible action (external payment, sending, irreversible transfer) | required; dual control mode is allowed |

**OVR-19 (MUST, L1).** A tool using this profile MUST declare its `side_effect` class. Core values are
`read`, `draft`, `write` and `irreversible`. This is an open enumeration as defined in
`09_idempotency-errors.md`. A recipient applies must-ignore to an unknown value and MUST NOT interpret it as
a weaker class.

**OVR-20 (MUST, L1).** The implementation MUST derive the default gate requirement from `side_effect` using
the table above. Consumer policy MAY strengthen the requirement, including requiring a gate where the
default allows none, and MUST NOT weaken it. Every policy requires a gate for `irreversible`.

**OVR-21 (MUST NOT, L1).** An implementation MUST NOT introduce another representation of the effect class.
Consumer-specific risk levels such as `stake` and `Tier` are adapter aliases. The adapter MUST map them to
`side_effect` without weakening the gate. This revision does not standardize the aliases.

## 7. Versioning of Revisions and Value Lifecycle

**OVR-22 (MUST NOT, L1).** The revision author MUST NOT rename the revision directory. The name `v1` is
fixed at creation because it occurs in every schema `$id`. The revision's `README.md` records its stage
(`draft` → `frozen`). A gate audit and a Git tag mark the freeze.

**OVR-23 (MUST, L1).** A frozen revision is immutable. The revision author MUST issue an incompatible change
in a new dated revision and keep the previous revision available to pinned consumers. Each event identifies
the revision that produced it.

**OVR-24 (MUST, L1).** Removing or incompatibly changing a core value MUST follow the deprecation sequence
`Active` → `Deprecated` → `Removed`. During the window the value remains valid and covered by vectors. The
revision author MUST NOT freeze a removal until the corpus proves both that the deprecated value is still
accepted and that the removed value is rejected after the window.

## 8. Glossary

The definitions are concise and **verifiable**: each specifies what follows from the term. The complete
normative formulation is in the "Normed in" column of the document; the terms are listed in the order they
appear in the workflow.

**OVR-25 (MUST, L1).** The revision author MUST define every term used normatively in this glossary and
identify its owning document. Each definition MUST state a testable consequence of the term.

| Term | Definition | Specified in |
|:--|:--|:--|
| **AgenTools extension** | An MCP extension with the identifier `dev.agentools/core` under SEP-2133. A breaking change gets a new identifier such as `…/core-v2`. | `01` |
| **Vendor key** | The sole profile data key in `_meta` is `dev.agentools/action`. Its object contains all profile fields. | `01` |
| **Negotiation** | Exchange of extension advertisements at the start of the connection: the party that has not announced the extension is not required to understand its fields, and the absence of an announcement is not an error. | `01` |
| **Tool Descriptor** | Tool declaration: `name`, `description`, `inputSchema`, `outputSchema`, and extension block. The unit used to calculate the `descriptor_digest`. | `02` |
| **`descriptor_digest`** | SHA-256 hash of the canonical serialization of the descriptor. Calculated during `prepare`, and verified during `commit`. A mismatch indicates a specific class of descriptor drift error, and is not a generic authentication or validation error. | `02` |
| **`content_origin`** | Optional tag indicating the origin of the argument's content (e.g., `untrusted_external`), which the runtime uses to route the call through an isolated path. | `02`, path – `10` |
| **`side_effect`** | Tool side-effect class (`read`, `draft`, `write`, `irreversible`) – the sole carrier of the effect classification; the gate requirement is derived from it. | `00` §6 |
| **Action** | A work unit with a log, lifecycle, and identity; everything known about it can be recovered from the log. | `03` |
| **Action Log** | A sequence of events that is append-only – the source of truth. The current state is a deterministic aggregation of the log, rather than a separately stored record. | `03` |
| **Folding (Fold)** | Deterministic state calculation from the log: the same log results in the same state in both PHP and Dart. | `03` |
| **`expected_prev_seq`** | The expected sequence number of the previous event, transmitted upon addition: a mismatch results in a typed version conflict error and requires rereading the journal and reconsidering the write. | `03` |
| **Executor Epoch** | A monotonic number assigned to each subsequent run after a failure: the journal discards commit events with the old epoch. This mechanism differs from an idempotent key and does not merge with it. | `03` |
| **Effect Registry** | Events for requesting, confirming, and rejecting an external effect: This is used to check if the effect has already been applied, before any subsequent application. | `03` |
| **Snapshot (Projection)** | Projection of the current state with a lifecycle, separate from the log: restoring a long chain of events does not necessarily require re-reading the log from the first event. The log remains complete in this case. | `03` |
| **`prev_hash` (hash chain)** | Hash of the previous entry in each log entry: tampering or deletion of an entry in the middle is detected by recalculating the chain. The hash canonicalization is the same for both implementations. | `03` |
| **`event_version` and upcasting** | The event schema version plus the transformation chain when reading: a recorded event is never modified, including fixes. | `03` |
| **prepare / preview / commit** | Two phases of a single operation under the same tool name: `prepare` performs a deterministic preview and makes no changes, while `commit` applies the changes and requires token confirmation. | `04` |
| **Confirmation Token** | An opaque, single-use, integrity-protected handle that covers the action, principal, tool name, `descriptor_digest`, `args_fingerprint`, validity period, and version; transmitted via a standard function call argument. A token that has expired, been re-used, presented by a different subject, or has a mismatched `fingerprint` is rejected. | `04` |
| **Proposal** | Versioned gate unit: modifying arguments creates a new proposal with a new token and a new preview, while the previous one is marked as superseded. The token is versioned to the proposal, not the action. | `04` |
| **Gate Resolution** | Gate state: `approve`, `reject`, `revoke`, `expire`. Modifying the resolution with a decision is not supported. | `04` |
| **Dual control** | Mode for the `irreversible` class, where the initiator's `prepare` and the subject's `commit` are different principals; runtime checks this as an invariant constraint on the commit. | `04` |
| **Resolution Event** | Mandatory audit record of the resolution: proposal, token, resolution, subject and their role, time, reason, hashes of arguments at the time of resolution and at the commit time. A match between the two hashes is a condition for allowing the commit. | `04` |
| **Clarification** | A parameter that is missing within a single logical call, but is required for the call to succeed. Not a gate: the clarification does not survive a restart and does not replace the confirmation. | `05` |
| **MRTR** | Single binding for clarification: the result of the call with the "requires input" flag plus a subsequent call with the response. The number of rounds and the persistence of the request state are not guaranteed by the protocol. | `05` |
| **Scenario / Step** | Declarative sequence of steps, interpreted identically by both runtimes; the step includes a condition, argument display, and failure paths. | `06` |
| **Expression** | Closed minimal grammar of conditions and mappings, calculated **only** by traversing the AST: compilation of the expression into host-language code is prohibited. | `06`, `schema/expression.md` |
| **Evaluator Limits** | Mandatory quantitative limits for evaluating an expression: AST depth, expression length, size of the projected collection, step or time budget. Exceeding these limits results in a type error, not a runtime error. | `06` |
| **Compensation (saga)** | An idempotent rollback of the `write` step, executed in reverse order; failure of the compensation — a distinct terminal state, different from the failure of the direct action. | `06` |
| **Long-running operation** | An operation whose result is not ready when the response is expected. Both paths are required: one through the counterparty's task and one synchronously without tasks. | `07` |
| **Task** | Optional feature for the counterparty: no scenario requires it as a hard dependency. The task identifier is logged until the first poll. | `07` |
| **"Needs Verification" State** | This is the state that an action enters when the task expires or is unknown after `prepare`, but before a confirmed `commit` result: automatic retry of the `commit` is prohibited without registry effect verification. | `07` |
| **Cooperative Cancellation** | Cancellation as a request, not as a result: an intermediate state "cancellation requested" is introduced, and the actual outcome is observed from the log. | `07` |
| **Audit Event** | Audit event taxonomy: splits the envelope and event log from the lifecycle events, but does not change the state. | `08` |
| **JCS** | Canonical JSON serialization according to RFC 8785: ECMAScript-compatible serialization of numbers, failure on `NaN`/`Infinity`, failure on duplicate keys, no hidden Unicode normalization. Foundation for key-based idempotency and golden-comparison. | `08` |
| **`trace_id` and span link** | Optional field for correlating log entries and linking a new span to a saved context: the entry is self-contained and independent of telemetry availability, and the long gate does not keep the span open. | `08` |
| **Baggage** | Context in which only opaque identifiers (session, tenant, scenario) are allowed; PDU, call arguments, and any part of the confirmation token are prohibited. | `08` |
| **Idempotent Key** | The commit deduplication key, which is generated by the **caller**: it expresses the intention and serves as the primary identifier for deduplication. | `09` |
| **`args_fingerprint`** | Hash of canonicalized arguments: detects argument mismatches upon repetition, but is not the primary identifier for deduplication. | `09` |
| **Deduplication States** | Exactly three: `new` – to perform; `duplicate-completed` – to return the saved result as is, including the error; `concurrent-in-flight` – to immediately return the conflict. Waiting for a concurrent request to complete is prohibited. | `09` |
| **Open Enumeration** | An enumeration expressed as a combination of known values plus a fallback branch for extensions: adding a value does not constitute a breaking change. | `09` |
| **Must-ignore** | Receiver Rule: An unknown enumeration value or an unknown key under our prefix is ignored, the message is not rejected, and the raw event is preserved entirely, without any loss. | `09` |
| **Error Object** | A single error object with a string code in a structured field; numeric codes from the reserved JSON-RPC range are not used. The tool's execution error is available to the model for self-correction. | `09` |
| **Three Principals** | Distinct final user, agent, and scope of action identified in the audit record. The specific token delegation scheme is not fixed. | `10` |
| **Published Schema** | Cable contract: **open** – unknown keys and values do not invalidate the document. Closing the published schema is prohibited. | `02` |
| **Authoring Schema** | A closed schema residing in `schema/authoring/` and used only by the revision linter to catch typos in examples and vectors. Generated by a generator, not manually edited. | `02` |
| **Test Vector** | Language-independent test case located in `fixtures/v1/`, containing references to the rules and specification version being tested. A rule without a test vector, or a test vector without a rule, are both considered errors by the linter. | `11` |
| **Harness Protocol** | Line-by-line JSON exchange between the runner and the SDK adapter via stdin/stdout, following the sequence "start → configuration → runs → stop"; fixtures and expectations belong to the runner, while the adapter only implements the behavior. | `11` |
| **Matching Runner** | A separate process that owns the fixtures and expectations, submits them to the `run` adapter, and determines the verdict. Therefore, it compares the observed state with the expectations, rather than relying on the verdict of the adapter (`CFH-7`, `CFH-12`). | `11` |
| **Implementation Adapter** | A separate SDK process that receives the inputs from the runner and returns the observed behavior. For each `run`, it produces exactly one `result`, but does not declare the run as completed (`CFH-10`…`CFH-12`). | `11` |
| **Failure severity** | `Severity` follows the rule keyword. MUST gives a failure and SHOULD gives a warning. A `Not testable` outcome requires a reason. The vector, adapter and runner derive severity from the rule (`CFH-17`…`CFH-21`). | `11` |
| **Baseline** | Known failure file: test passes only if actual failures are a subset of the baseline; also, if the baseline test started, it's considered an error. | `11` |
| **Golden File** | This file represents the canonical format (UTF-8 without BOM, LF, sorted keys, fixed indentation, revision and version metadata for the fixture); comparison is performed first structurally, then byte-by-byte. | `11` |
| **Test Pair** | Vector where the delivered standard is demonstrably different from the calculated canonical form of the original document; the expected discrepancy differentiates the adapter that calculated the result from the adapter that returned the standard (`CFH-40`, `CFH-41`). | `11` |
| **Merge Gate Layer** | One of the four ordered stages of a CI gate: lint/normalization, freshness of derivatives, implementation tests, or cross-language corpus. A stage without a subject is not counted, and merging is only possible after all applicable layers (`CFH-27`…`CFH-32`) have been successfully completed. | `11` |
| **Lockstep** | Verification in CI to check which version of the specification is declared by each SDK's manifest: discrepancies between implementations and versions are detected before running vectors. | `11` |
| **GREASE vector** | A synthetic vector with a known or unknown value/key, which is mandatory from the first release: it proves that `must-ignore` is working, not just declared. | `11` |
| **Run Report** | A machine-readable report with a deterministic order, identifier, and outcome for each vector, along with its rule markers and a summary of levels. The absence of the `result` field for at least one submitted vector prevents the run from being declared successful (`CFH-52`…`CFH-54`). | `11` |
| **Compliance Level** | `L1`, `L2`, or `L3` – cumulative maturity of the implementation; the level corresponds to the string of each rule, and the threshold for the statement is defined in section 4. | `00` §4 |
| **Revision** | The `spec/v1/` directory, its documents and schemas, and its `fixtures/v1/` corpus. Its name is fixed, and `README.md` gives its stage. | `00` §7 |

## 9. Out of scope by design

The section is one-way normative: the items listed by the revision are **not standardized**, and relying on
them for compliance is prohibited. This is explicitly stated because silence is interpreted as a blank,
which is then filled in with assumptions made by two different implementations.

**OVR-26 (MUST NOT, L1).** An implementation MUST NOT infer requirements for the mechanisms in the fenced
block below and MUST NOT claim conformance on the basis of supporting them. They are outside the contract
and its test vectors. Consumers can implement them separately.

<!-- legacy-lexicon-allowed:start -->

**Mechanisms from the previous MCP era** (`DR-01` §A3, D20) – revision `v1` written for modern systems only,
as of `2026-07-28`, and none of the listed mechanisms are part of it, even in a "supported for
compatibility" form. **It is prohibited to build upon this:**

- `initialize` as the phase of establishing a connection and any subsequent states derived from it;
- The `Mcp-Session-Id` header and the server session built upon it;
- Server-initiated requests (requests from the server to the client as a mechanism for dialogue);
- SSE-resumability: `Last-Event-ID`, resumable event stream GET;
- `roots/`, `sampling/`, and `logging/` as features offered by the vendor;
- DCR (Dynamic Client Registration) as a method for obtaining client identity;
- HTTP+SSE as a transport.

The reason for the failure is that there is no implementation, no migration cost in either direction, and
supporting both versions would double the conformance matrix for zero users.

<!-- legacy-lexicon-allowed:end -->

The remaining boundaries of the legacy lexicon are not marked and are listed in plain text:

- **Agent Memory** (`DR-01` §C8). The action log and agent context/memory (message history, compaction,
long-term facts) are two separate storage areas. The revision only describes the lifecycle of an action and
refers to memory using an optional pointer: it does not store, normalize, or validate the contents of the
memory. There is no standard for memory at the protocol level, so there is nothing to normalize.
- **Retention, storage, and access to the log** (`DR-01` §C7). The format for canonicalization and the hash
chain are standardized, and the two implementations must agree on these. The retention period, physical
storage, and access model are determined by the consumer's policy.
- **Delegation Claim Scheme** (`DR-01` §I3). The audit requires distinguishable principals in the audit
record, but the specific token delegation mechanism does not specify: token exchange profiles for agents on
the audit date are not ratified.
- **A custom IDL on top of JSON** (`DR-01` §J6). The transport layer is already JSON; adding a layer of
contracts described in an intermediate language with schema generation would be beneficial. Code generation
from schemas provides a type framework, but does not provide validation.
- **Multi-agent behavior** (a consequence of §A3 – the mechanism is not named in any of the `DR-01`
solutions). The revision describes one agent as the principal actor; protocols for coordinating multiple
agents, role assignment, and the transfer of actions between agents are not standardized.
- **Tool discovery** (consequence of §A3 – the mechanism is not named by any of the `DR-01` solutions). The
question of how a consumer learns about the composition of the tool catalog is a matter for the vendor and
the runtime environment; the revision normalizes the profile of a **tool that has already been declared**.

## Decision coverage DR-01

**OVR-27 (MUST, L1).** The revision author MUST end each document with a decision-to-rule table headed
`## Decision coverage DR-01`, with one row per decision assigned to that document in the matrix. When two
documents cover one decision, each cites a rule for its own subject.

A line for each solution from this document's matrix; the combination of tables covering all twelve revision
documents is checked automatically at the end of the authoring phase.

| Decision | Rules |
|:--|:--|
| §0 (three overarching principles) | OVR-3, OVR-4, OVR-5 |
| §A3 (modern-only, target pin) | OVR-1, OVR-2, OVR-26 |
| §C7 (boundary: retention of the log outside of the audit) | OVR-26 |
| §C8 (agent memory outside of revision) | OVR-26 |
| §E5 (schematic hygiene: offline `$ref`) | OVR-17 |
| §E6 (no expansion points "reserved") | OVR-5 |
| §E7 (Active → Deprecated → Removed) | OVR-24 |
| §I3 (boundary: claim-delegation scheme is not fixed) | OVR-26 |
| §J6 (boundary: own IDL rejected) | OVR-26 |
| D7 (L1/L2/L3 levels and claim thresholds) | OVR-12, OVR-13, OVR-14 |
| D19 (catalog name finalized, stage - in README) | OVR-22, OVR-23 |
| D20 (legacy vocabulary is generally prohibited due to authoring) | OVR-2, OVR-26 |
| D41 (grammar of the normative string, markers) | OVR-6, OVR-7, OVR-8, OVR-9, OVR-10, OVR-11 |
| Anti-regression №1 (single list – single `$defs`) | OVR-16 |
| Anti-regression №2 (more strict prose scheme) | OVR-18 |
| Anti-regression №5 (`description` does not define a standard) | OVR-15 |
| Anti-regression №6 (`$ref` resolved offline) | OVR-17 |
| Anti-regression No. 7 (revision is not renamed) | OVR-22 |
| Unified `side_effect` model (boundary with document `04`) | OVR-19, OVR-20, OVR-21 |
| Glossary as a Condition for Document Consistency | OVR-25 |
| Coverage Matrix as a Section of Each Document | OVR-27 |

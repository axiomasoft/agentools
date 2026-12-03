# 11 — Conformance: harness protocol, severity, baseline, four-layer CI gate, golden, lockstep

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, grammar rules,
> levels of conformance and their thresholds — `00_overview.md`; JSON canonicalization and the serialized form
> of the golden file — `08_audit-observability.md`; error object and codes — `09_idempotency-errors.md`; types
> of log events — `03_action-lifecycle.md`. Normative keywords — according to
> [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document specifies the **conformance boundary**: how the conformance runner interacts with the
implementation, how failures are strictly handled, how known failures are no longer a dumping ground, how
change merging is blocked, how golden pairs are compared, and **what message is sent to the adapter** when a
pair is found, and how two implementations stay on the same version.

The document's specification is defined by three facts. First: conformance is the only machine-enforced
protection against discrepancies between two implementations, and therefore its rules reside in the
specification, not in the runner's code. The runner, which possesses the standard, verifies its own
compliance: a "green run" would mean that the runner and the standard are in agreement. Second: the main way
to achieve a "green run" that checks nothing is a silent pass, meaning that the unavailable option of the
counterparty receives a **named status with a reason**, rather than silence. Third: the comparison of the
standard is normalized by a review from the **procedure and its input** – the standard itself is already
normalized by document `08`, while the subject of comparison must remain the implementation, not the
verification tool.
RAG: ✅ 2026-07-26 — R-11 §10: Severity model from the normative vocabulary and a separate "Not testable" status – in `modelcontextprotocol/conformance` (PR #372); harness in a separate process with line-by-line exchange via stdin/stdout – Bowtie (IHOP) and conformance runner for protobuf; traceability "verification ↔ specification point" via conformance files – in the same location.

The document level is `L1` without any specified deviations (`00_overview.md` §4): the conformance boundary
is within the scope of the core level, and a rule defined at a higher level would not be checked in an
implementation claiming to have a core.

---

## 1. Document Boundaries

The document defines the `harness` protocol (message composition, sequence, fixture ownership), extracts
strict failure semantics from the normative text, and defines the status of unavailable features. It also
includes a four-layer merge gate, a procedure for comparing golden pairs, and **a method for delivering the
golden pair to the adapter**, lockstep versioning, separation of the published schema and the authoring
schema in terms of their conformance implications, mandatory GREASE vectors, and a run report format.

It **does not** normalize: the canonical form of the `golden` file and the rules for canonicalizing JSON
(documents `08`, `AOB-34`…`AOB-44` – the sole source; the actual document references them and does not
redefine them), the level of compliance statement thresholds (`OVR-13`), the syntax of the rule string, and
the list of document prefixes (`00_overview.md` §3), the composition of the test vector beyond two tracing
fields (revision body), the error object, and the list of codes (document `09`), the runner and adapter
device – the language, libraries, directory layout, report file format on disk (contour implementation), as
well as the composition of the layer 2 CI gate artifacts **on the SDK side** (section 6 – explicitly named
boundary).

## 2. Harness Protocol

**CFH-1 (MUST, L1).** The conformance runner and implementation adapter MUST exchange one JSON message per
line, encoded in UTF-8 without a byte order mark and terminated by `LF`. The runner writes to the adapter's
standard input and reads its standard output.

**CFH-2 (MUST NOT, L1).** Adapters MUST NOT write anything except harness protocol messages to standard
output. Diagnostics, runtime warnings and traces MUST go to standard error.

**CFH-3 (MUST, L1).** The exchange MUST proceed through `start`, `config`, runs and `stop` in order. Each
vector has one `run` message, optionally preceded by the golden-pair delivery in section 8. Adapter
responses (`ready`, `event`, `result`) do not advance the phase or run number.

**CFH-4 (MUST, L1).** The `start` message MUST declare the harness protocol version and target specification
revision. The adapter MUST answer with `ready` containing the SDK name, revision from its manifest and
claimed conformance level. An incompatible protocol version MUST fail the exchange before any vector runs.

**CFH-5 (MUST, L1).** Each harness message type MUST use a constant `type` tag in
`schema/harness-protocol.json`. The set of types MUST be closed. Extending it requires a protocol version
change in `start` (`OVR-24`).

**CFH-6 (MUST, L1).** A recipient encountering an unknown harness message type MUST fail the run. The wire
must-ignore rule in document `09` applies only to messages between implementations.

**CFH-7 (MUST, L1).** The runner MUST own fixtures and expectations. An adapter MUST receive vector data in
harness messages and MUST NOT read the corpus through files, directories or environment variables carrying
paths.

**CFH-8 (MUST NOT, L1).** Runner messages MUST NOT transmit the expected outcome, expected events, verdict
or expected comparison result. Fixture data, including the golden reference in section 8, is adapter input.
The runner computes the verdict.

**CFH-9 (MUST, L1).** The `config` message MUST fix the run's time and random source used to derive
identifiers. The adapter MUST use these inputs in place of system sources throughout the run (`ALC-12`).

**CFH-10 (MUST NOT, L1).** The runner and adapter MUST NOT embed one another. The adapter runs in a separate
process. The runner MUST NOT call the implementation under test in-process.

**CFH-11 (MUST, L1).** For every `run` the adapter MUST return exactly one `result` with an outcome from the
closed list `completed`, `failed`, `not_testable`. A `not_testable` outcome MUST carry a reason.

**CFH-12 (MUST NOT, L1).** The adapter MUST NOT decide whether the vector passed. It reports observed
events, outcomes and computed values. The runner MUST compare them with expectations to determine the
verdict.

## 3. "Rule ↔ Vector" Tracing

**CFH-13 (MUST, L1).** Every corpus vector MUST carry a nonempty `spec_rule_ids` list and its `spec_rev`.
Both fields are required in the vector file and the body of the `run` message.

**CFH-14 (MUST, L1).** Coverage MUST be checked in both directions. An uncovered `MUST` or `MUST NOT` and a
vector referring to a nonexistent rule are errors. An uncovered `SHOULD` or `SHOULD NOT` produces a warning.

**CFH-15 (MUST, L1).** The revision rule index MUST be generated deterministically from the normative
documents. A difference from the committed index MUST fail layer 1 of the gate in section 6.

**CFH-16 (MUST NOT, L1).** Revision authors and run reports MUST NOT claim that referencing a rule
identifier proves its behavior was tested. Reviewers assess whether the vector actually exercises the rule.

## 4. Failure Severity and Not Testable Outcomes

**CFH-17 (MUST, L1).** Failure severity MUST follow the covered rule's normative keyword. A violation of
`MUST` or `MUST NOT` fails the run. A violation of `SHOULD` or `SHOULD NOT` produces a warning.

**CFH-18 (MUST NOT, L1).** Vectors, adapters and runners MUST NOT set severity through a separate field or
configuration. The rule line is authoritative (`OVR-12`).

**CFH-19 (MUST, L1).** A rule check in the report MUST have one of four outcomes, pass, fail, warning or
`Not testable`. The report MUST print a reason for every `Not testable`.

**CFH-20 (MUST, L1).** A rule intrinsically untestable by a vector, such as a capability available only when
advertised by a peer, MUST carry `Not testable: <reason>` on its own rule line under `00_overview.md` §3.
The generated index obtains the reason there.

**CFH-21 (MUST NOT, L1).** The runner MUST NOT count `Not testable` as a passed vector toward a claimed
level threshold (`OVR-13`).

## 5. File of Known Failures

**CFH-22 (MUST, L1).** Known failures MUST be held in a separate file supporting both scenario and
scenario:check granularity. Per-check entries avoid suppressing other checks in the same scenario.

**CFH-23 (MUST, L1).** A run MUST succeed only if the set of actual failures is a subset of the
known-failures file. Compare set members, since an equal count can hide different failures.

**CFH-24 (MUST, L1).** If a check listed in known failures now passes, its stale entry MUST fail the run.

**CFH-25 (MUST, L1).** Each known failure entry MUST carry the identifier of the violated rule and a link to
a tracked issue.

**CFH-26 (MUST NOT, L1).** The known-failures file MUST NOT include GREASE vectors (section 11) or
`Not testable` outcomes.

## 6. Four-Layer Merge Gate

**CFH-27 (MUST, L1).** Gate layer 1 MUST lint and normalize revision documents and schemas with
deterministic output. Any difference between a regenerated artifact and its committed version fails the
layer.

**CFH-28 (MUST, L1).** Gate layer 2 MUST regenerate the derived rule index and closed authoring schemas and
verify that they match the committed versions.

The portion of Layer 2 related to artifacts **on the SDK side** is not subject to revision: its scope
depends on the open decision regarding the role of code generation in implementations and is determined by
the implementation of the boundary. This revision does not predetermine this choice and does not move the
boundary of Section 7.

**CFH-29 (MUST, L1).** Gate layer 3 MUST run each implementation's unit and integration tests.

**CFH-30 (MUST, L1).** Gate layer 4 MUST run the cross-language vectors and golden pairs through both
implementations.

**CFH-31 (MUST, L1).** The layers MUST execute in the declared order. Any failing layer in either language
MUST block the merge.

**CFH-32 (MUST NOT, L1).** A layer with nothing applicable in a deployment MUST NOT silently pass. Its
inapplicability MUST be declared with a reason.

## 7. Code Generation Boundary

The ceiling for this section is reproduced verbatim and cannot be reopened for revision: **"code generation
is only the type skeleton, not a source of validation."** It describes the boundary of what is acceptable,
rather than specifying the tools for a particular implementation.

**CFH-33 (MUST NOT, L1).** Code generated from revision schemas MUST NOT serve as the source of validation.
Generation may supply type scaffolding and enumeration stubs. Validation and logic are handwritten and
covered by conformance.

**CFH-34 (MUST NOT, L1).** Revision authors MUST NOT infer a change to the rule from an implementation's
choice to use or omit code generation. The rule limits how generation may be used. Handwritten types
conform.

## 8. Golden Pairs: Overview, Comparison, and Delivery

**CFH-35 (MUST, L1).** A golden file MUST contain its source document's canonical form as specified by
`AOB-44` and MUST carry metadata for the specification revision and fixture version.

**CFH-36 (MUST, L1).** Golden comparison MUST first compare the parsed structures and then compare bytes as
a secondary signal. A structural mismatch signals protocol drift. A byte mismatch with equal structures
signals serialization drift.

**CFH-37 (MUST NOT, L1).** The runner MUST NOT canonicalize the source document itself and compare that
result with the golden reference. The adapter MUST compute the canonical form.

**CFH-38 (MUST, L1).** The runner MUST deliver the golden pair in a separate `golden_pair` harness message
immediately before the same vector's `run`. It carries the vector identifier, fixture version, source
document and reference (`CFH-37`).

**CFH-39 (MUST, L1).** The `golden_pair` message MUST carry the reference as the original UTF-8 byte string
stored in the corpus. Parsing it before delivery would erase the distinction checked in the byte comparison
(`CFH-36`).

**CFH-40 (MUST NOT, L1).** The adapter MUST NOT use the delivered reference as input, a template or a
completion signal when canonicalizing the source. A control pair with a deliberately different reference
distinguishes a computed result from an echoed reference.

**CFH-41 (MUST, L1).** The corpus MUST include a control pair whose reference deliberately differs from the
canonical form of its source. Its expected comparison outcome MUST be a mismatch (`CFH-40`).

**CFH-42 (MUST, L1).** The adapter MUST return the computed canonical form of the source as a byte string in
`result`.

**CFH-43 (MUST, L1).** The adapter MUST also return the canonical form of the parsed reference in `result`.
The runner MUST compare it with the delivered bytes to check canonicalization idempotence.

**CFH-44 (MUST, L1).** The fixture version in `golden_pair` MUST match the fixture version within the
delivered reference bytes. The runner MUST check this equality (`CFH-40`).

## 9. Lockstep Versioning

**CFH-45 (MUST, L1).** Each specification revision MUST have its own identifier. The runner MUST accept it
as a run parameter and declare it in `start`.

**CFH-46 (MUST, L1).** Each SDK's manifest MUST declare its implemented specification revision. The adapter
MUST repeat that declaration in `ready`. The manifest owns the claim.

**CFH-47 (MUST, L1).** A mismatch between target and adapter revisions MUST fail the run before the first
vector. The merge gate MUST also compare the two SDK manifests.

## 10. Two Schemas and Their Conformance Implications

**CFH-48 (MUST, L1).** Revision examples and corpus vectors MUST be checked against the closed form of the
same schemas in `schema/authoring/`. Published wire schemas remain open.

**CFH-49 (MUST, L1).** The corpus MUST contain a vector showing that both implementations accept a document
with an extra top-level key while the linter rejects it. Check both outcomes explicitly.

## 11. GREASE vectors

**CFH-50 (MUST, L1).** From the first release, the mandatory conformance set MUST include GREASE vectors
with a deliberately unknown event kind, error category and extension key.

**CFH-51 (MUST, L1).** Both implementations MUST execute the GREASE vectors on every run.

## 12. Run Report and Target Level

**CFH-52 (MUST, L1).** The run report MUST be machine-readable with deterministic record ordering. It MUST
give each vector's identifier, outcome and rule identifiers and include a summary by conformance level.

**CFH-53 (MUST, L1).** The report MUST substantiate the claimed level. It MUST explicitly list non-passing
`L3` vectors (`OVR-13`). Claim thresholds are defined in the overview.

**CFH-54 (MUST NOT, L1).** The runner MUST NOT mark a run successful if any submitted vector lacks a
`result` message.

**CFH-55 (MUST, L1).** A runner checking an MCP server against pin `2026-07-28` MUST expect
`MissingRequiredClientCapabilityError` with code `-32003` and `UnsupportedProtocolVersionError` with code
`-32004`, as defined by that pin. It MUST NOT infer these numbers from prose about code ranges. AgenTools'
own errors still follow `IDE-27`.
RAG: — (repo-grounded: `plans/AGENTOOLS/findings/P1-mcp-final-delta.md`, section 5; pinned `schema.json` commit `9d700ed6`; `09_idempotency-errors.md` informative block `IDE-27`).

## 13. Exchange Scheme and Examples

`schema/harness-protocol.json` describes **one** harness protocol message. The root node declares a field
tag and the union of all message types, while the `oneOf` branches specify the mandatory composition of each
type and its tag constant; the `oneOf` branches are the sole carrier of the list of types (`CFH-5`). The
schema is designed so that an example of a single message is structurally aligned with the root (`OVR-18`).
The published and open schema exists; a derived, closed variant resides in `schema/authoring/` and is
generated by `tools/close_schema.py`.

The `1.1` corrective carrier protocol expresses runner-owned dependencies using a closed pair of
`probe_call`/`probe_result`, without adding product-specific rules. The `run.vector` body contains only
`spec_rev`, `spec_rule_ids`, `conformance_level`, `given`, and `script`; `id`, `title`, `vector_class`, and
`expect` remain within the runner. The `probe_call` carries the `vector_id`, which is unique within the
`probe_id`, one of the six types of `HarnessObservation`, and the actual boundary operation; the
`probe_result` returns the fixture-owned response. The runner constructs `tool_calls`/`observations` only
from the `probe transcript`, so identical fields in the `result` are a violation of the protocol;
`result.final_state` is mandatory and normalized by the action state schema.

A typical example is the delivery message for the `golden-pair` (`CFH-38`, `CFH-39`, `CFH-44`): the standard
is provided as a byte string, and the version of the fixture is duplicated in the message field for
verification by the runner. The expected comparison result is not carried by the message.

```json
// example: harness-protocol.json
{
  "type": "golden_pair",
  "vector_id": "jcs-non-bmp-keys",
  "fixture_version": "1.0.0",
  "input": {
    "😀": 1,
    "a": 2
  },
  "golden": "{\"a\":2,\"\\ud83d\\ude00\":1}\n"
}
```

Exchange 1 – Core-level vector without a golden pair. The runner announces the protocol version and
revision, the adapter responds with a manifest and the declared level, non-deterministic inputs are recorded
in `config`, the observed event arrives as a separate message, and the result is a single `result`.

```text
// schema/harness-protocol.json exchange, one message per line, → runner, ← adapter
→ {"type":"start","harness_protocol_version":"1.1","spec_rev":"v1"}
← {"type":"ready","sdk":"agentools-php/0.1.0","spec_rev":"v1","declared_level":"L1"}
→ {"type":"config","fixed_clock":"2026-09-01T00:00:00Z","fixed_seed":"harness-0001"}
→ {"type":"run","vector_id":"cnf-token-single-use","vector":{"spec_rule_ids":["CNF-16","CNF-20"],"spec_rev":"v1"}}
← {"type":"event","vector_id":"cnf-token-single-use","kind":"confirmation_resolved","payload":{"decision":"approve"}}
← {"type":"probe_call","vector_id":"cnf-token-single-use","probe_id":"tool-spy","probe_kind":"tool_boundary","operation":{"tool":"demo_probe","phase":"commit","args":{"value":"x"}}}
→ {"type":"probe_result","vector_id":"cnf-token-single-use","probe_id":"tool-spy","probe_result":{"tool_result":null}}
← {"type":"result","vector_id":"cnf-token-single-use","outcome":"completed","final_state":"completed"}
→ {"type":"stop"}
```

Exchange 2 delivers the canonicalization input and reference in `golden_pair` immediately before `run`
for the same vector (`CFH-38`). The adapter returns the canonical forms of the source and parsed
reference (`CFH-42`, `CFH-43`). The runner compares structures first and bytes second (`CFH-36`).

```text
// schema/harness-protocol.json exchange, one message per line, → runner, ← adapter
→ {"type":"start","harness_protocol_version":"1.1","spec_rev":"v1"}
← {"type":"ready","sdk":"agentools-dart/0.1.0","spec_rev":"v1","declared_level":"L1"}
→ {"type":"config","fixed_clock":"2026-09-01T00:00:00Z","fixed_seed":"harness-0001"}
→ {"type":"golden_pair","vector_id":"jcs-number-forms","fixture_version":"1.0.0","input":{"n":1e2},"golden":"{\"n\":100}\n"}
→ {"type":"run","vector_id":"jcs-number-forms","vector":{"spec_rule_ids":["AOB-38","AOB-44","CFH-36"],"spec_rev":"v1"}}
← {"type":"result","vector_id":"jcs-number-forms","outcome":"completed","final_state":"completed","canonical":"{\"n\":100}\n","canonical_golden":"{\"n\":100}\n"}
→ {"type":"stop"}
```

The third revision exchange is not applicable: the control pair `CFH-41` differs from exchange 2 only in the
content of the transmitted data, not in the message format.

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §J1 (harness protocol, IHOP-based: sequence, fixture ownership) | CFH-1, CFH-2, CFH-3, CFH-4, CFH-5, CFH-6, CFH-7, CFH-8, CFH-9, CFH-10, CFH-11, CFH-12 |
| §J2 (vector ↔ rule tracing, bidirectional verification) | CFH-13, CFH-14, CFH-15, CFH-16 |
| §J3 (severity from the normative text, status "Not testable") | CFH-17, CFH-18, CFH-19, CFH-20, CFH-21 |
| §J4 (baseline known failures with anti-aging protection) | CFH-22, CFH-23, CFH-24, CFH-25, CFH-26 |
| §J5 (four-layer CI gate, layer 2 – as part of revision) | CFH-27, CFH-28, CFH-29, CFH-30, CFH-31, CFH-32 |
| §J6 (code generation – only type skeleton, boundary) | CFH-33, CFH-34 |
| §J7 (standard: two-stage comparison, pair delivery) | CFH-35, CFH-36, CFH-37, CFH-38, CFH-39, CFH-40, CFH-41, CFH-42, CFH-43, CFH-44 |
| §J8 (lockstep versioning of revisions, runners, and manifests) | CFH-45, CFH-46, CFH-47 |
| §J9 (two diagrams: open wire, authentication closed — conformance consequence) | CFH-48, CFH-49 |
| §E4 (Grease vectors from the initial release) | CFH-50, CFH-51 |
| D7 / `OVR-13` (maturity levels and form of the run report) | CFH-52, CFH-53, CFH-54 |
| MCP pin `2026-07-28` (actual core error codes) | CFH-55 |

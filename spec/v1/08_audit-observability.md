# 08 — Audit & Observability: Custom audit taxonomy, JCS canonicalization, span links, cost, and baggage

> Specification revision: `v1` (contents and status — `README.md`). The basis for the wire protocol is the MCP
> revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> and conformance levels are defined in `00_overview.md`; the event envelope, correlation, and log hashing are
> described in `03_action-lifecycle.md`; the confirmation gate and decision audit are detailed in
> `04_confirmation.md`; and scenarios, limits, and compensation are outlined in `06_scenarios.md`. Key terms
> according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document standardizes **audit and observability**: a custom taxonomy of audit events, their placement in
the action log, JSON canonicalization used by the descriptor aggregator, an idempotency key, a log hash
chain, and golden comparisons, as well as the distinction between a record that proves a fact and telemetry
that aids debugging.

The document's structure is defined by three facts:

First: the external vocabulary of semantic agreements for model call attributes is **not stabilized** – none of its attributes have a "Stable" status, and renaming occurs through a compatibility flag; this vocabulary does not become a normative schema, so the audit schema is custom, and the translation into a foreign vocabulary is done through a separate adapter with its own mapping version.

Second: the external vocabulary does not provide any cost metrics, so the cost is calculated using the recorded token consumption.

Third, waiting for a gate decision can take hours or days. An open span across that interval would
outlive a process restart and distort backend aggregates. The journal preserves the context needed to
link a new commit span to the completed prepare span.

The default document level is `L3` (`00_overview.md` §4). The explicitly defined exception is the
"canonicalization" section, which is `L1` because it depends on the parity of idempotent and digest keys
between two implementations, and the core implementation uses it from the outset. The schema for the
document is `schema/audit-event.json`; the document does not define states or transitions.

---

## 1. Document Boundaries

The document defines the taxonomy of audit events and their location in the log, the composition of what is
excluded from the audit, the trace correlation field, the rules for spans around the gate, the custom cost
metric, baggage limitations, JSON canonicalization, and the serialized format of the golden file.

It **does not** normalize: the event log, the summary, and the transition table (document `03` is the only
repository), the gate mechanism, and the audit record of the decision (document `04`), the idempotency key
formula and the codes for typed errors (document `09`), the two-stage golden comparison procedure, and the
versioning of fixtures (document `11`), the retention period for the log, the physical storage location, and
the access model (`00_overview.md` §9), and the implementation of the export adapter (SDK).

The name, composition, and version of the telemetry dictionary are external facts: the revision specifies
the **boundary** with it and the adapter's responsibilities, rather than the content of the external
dictionary (`00_overview.md`, `OVR-4`).

## 2. Audit Event and its Place in the Log

**AOB-1 (MUST, L3).** An audit event MUST be a record in the same action journal as lifecycle events and
MUST use the unmodified envelope from document `03` (`ALC-5`). Its schema references the existing envelope
definitions. Separate journals could not recover the total order by comparing timestamps (`ALC-7`).

**AOB-2 (MUST, L3).** An audit event MUST have a `kind` of the form `audit.<name>` and MUST NOT appear in
the list of lifecycle event kinds in section 3 of document `03`. Audit kinds describe what happened and why.

**AOB-3 (MUST NOT, L3).** Implementations MUST NOT infer an action state transition from an audit event. The
lifecycle extension branch handles it under `ALC-15`, recording it in full with its own `seq` and hash-chain
entry. It leaves the state intact and introduces no transition under `ALC-14`.

**AOB-4 (MUST NOT, L3).** Implementations MUST NOT reject a journal because it contains an audit event and
MUST NOT exclude audit records from `seq` numbering or the hash chain.

**AOB-5 (MUST NOT, L3).** Revision authors MUST NOT introduce an audit kind for a fact that already has a
designated record. The `confirmation_resolved` event carries the gate decision audit body (`CNF-40`,
`CNF-41`). Requests, acknowledgments and rejections of external effects likewise have designated records
(`ALC-24`).

## 3. Audit Taxonomy

**AOB-6 (MUST, L3).** The audit event enumeration MUST be open. Its sole definition in
`schema/audit-event.json` uses `oneOf` with a `const` branch for each known kind and a product-prefix
extension pattern. The extension MUST exclude the `audit.` namespace or a known value would match two
branches and fail validation.

**AOB-7 (MUST, L3).** Each audit kind MUST name its producer in the table below. The producer is the
revision rule whose execution generates the event. A kind without a producer has no place in the revision
(`OVR-5`).

**AOB-8 (MUST, L3).** Each observed fact MUST be recorded with the kind and `payload` specified in the table
below. The table MUST be the sole mapping. An unlisted kind the implementation does not recognize MUST
follow the must-ignore rule in document `09`. Record it as observed and leave the action state intact.

| `kind` | Manufacturer | When it occurs | Required `payload` |
|:--|:--|:--|:--|
| `audit.policy_evaluated` | `CNF-3`, `CNF-4`, `CNF-5` | Verdict of the policy evaluation is calculated | `tool_name`, `side_effect`, `verdict` |
| `audit.cost_recorded` | §H4 of this document, in addition to `ALC-17` | records the result of the model call | `tokens_in`, `tokens_out`, `amount_minor`, `currency`, `price_table_version` |
| `audit.limit_exceeded` | `SCN-21` | Whether the computation limit or execution limit has been exceeded | `limit_name`, `limit_value`, `observed` |
| `audit.scenario_run_finished` | `SCN-28` | Scenario run completed | `scenario_id`, `outcome` |
| `audit.compensation_executed` | `SCN-24`, `SCN-27` | Compensation is executed | `scenario_id`, `step_id` |

**AOB-9 (MUST, L3).** Each policy verdict evaluation MUST emit `audit.policy_evaluated` with the tool name,
side-effect class and verdict. This explains why a gate did not prompt.

**AOB-10 (MUST, L3).** An `audit.cost_recorded` event MUST carry separate input and output token counts, the
calculated integer amount in minor units, the currency code and the version of the price table used.

**AOB-11 (MUST, L3).** An `audit.limit_exceeded` event MUST carry the limit name, its effective value and
the observed quantity. `SCN-21` defines the typed error.

**AOB-12 (MUST, L3).** An `audit.scenario_run_finished` event MUST carry the scenario identifier and a run
outcome from the closed list in `SCN-28`. If compensation stopped, it must also identify the step where it
stopped (`SCN-27`). This is the sole run outcome record (`SCN-2`).

**AOB-13 (MUST, L3).** An `audit.compensation_executed` event MUST carry the identifiers of the scenario and
the compensated step. The compensation action has its own journal under `SCN-2`. This event links the step
to its run.

## 4. What is not included in the audit

**AOB-14 (MUST, L3).** An audit event's `payload` MUST contain only identifiers, enumeration values, digests
and integers. It MUST NOT carry raw user text, tool argument values or domain record bodies. The upstream
gateway masks personal data. This revision neither stores nor transmits unmasked personal data.

**AOB-15 (MUST, L3).** A monetary amount in `payload` MUST be an integer in minor units accompanied by its
ISO 4217 currency code. Implementations MUST NOT record a floating-point amount (`AOB-35`).

**AOB-16 (MUST NOT, L3).** Audit events MUST NOT contain a confirmation token or any part of it. Only the
decision audit records evidence of token presentation (`CNF-37`). The prohibition extends to telemetry
(`AOB-28`) and baggage (`AOB-30`).

## 5. Trace Correlation

**AOB-17 (MAY, L3).** A journal record MAY carry a `trace` correlation block with trace and span
identifiers. The block belongs in the `payload` under the closed-envelope rule `ALC-5`.

**AOB-18 (MUST NOT, L3).** Implementations MUST NOT make journal writes depend on telemetry availability. An
unavailable exporter MUST NOT prevent an event from being recorded or change its content. The journal is
authoritative for compliance and telemetry supports debugging.

**AOB-19 (MUST NOT, L3).** Implementations MUST NOT use the trace identifier as an action identifier,
idempotency key or basis for deduplication. They MUST NOT reconstruct facts missing from the journal from
telemetry.

## 6. Span and Long Gate

This section describes the `span` and `long_gate` features, which are used to improve the performance of the network.

The `span` feature allows you to create a virtual network interface that spans multiple physical network interfaces. This can be useful for:

* Creating a high-bandwidth network connection
* Isolating traffic between different parts of the network
* Improving the performance of applications that require high bandwidth

The `long_gate` feature allows you to create a virtual network interface that acts as a gateway between two physical network interfaces. This can

**AOB-20 (MUST, L3).** The prepare span MUST end when the proposal is recorded (`confirmation_requested`).
Its context MUST be persisted in the journal's `trace` block (`AOB-17`) so apply can correlate with prepare
after an arbitrary delay.

**AOB-21 (MUST, L3).** On apply, the implementation MUST start a new span and MUST link it to the saved
context with a span link. The link captures the causal relationship between two intervals of work.

**AOB-22 (MUST NOT, L3).** Implementations MUST NOT keep a span open while waiting for a gate decision or
for a long-running operation. A decision can take hours or days (`04_confirmation.md`), distorting
aggregates and outliving the process.

## 7. Cost

**AOB-23 (MUST, L3).** The implementation MUST calculate the cost of an action from recorded token usage and
its own price table. The event records the version used (`AOB-10`).

**AOB-24 (MUST NOT, L3).** Implementations MUST NOT derive cost from peer response fields absent from the
journal or retroactively recalculate recorded costs using a new price table. A newly priced view is derived
data (`ALC-31`).

## 8. Export Adapter

**AOB-25 (MUST, L3).** A separate adapter MUST map journal entries to the external telemetry vocabulary.
Version the mapping independently of this revision so attribute renames can ship independently.

**AOB-26 (MUST NOT, L3).** Audit schemas and revision rules MUST NOT embed external telemetry attribute
names in their data contracts. Those names belong exclusively to the adapter. An upstream rename requires no
schema change (`AOB-27`).

**AOB-27 (MUST, L3).** The adapter MUST use current vocabulary names, including `gen_ai.provider.name` for
the model provider and `input_tokens` and `output_tokens` for token usage. It MUST NOT use their legacy
aliases.
RAG: ✅ 2026-07-26 — R-11 §12: Renaming of `gen_ai.system` → `gen_ai.provider.name`, and `usage.prompt_tokens`/`completion_tokens` → `input_tokens`/`output_tokens`; transition via opt-in `OTEL_SEMCONV_STABILITY_OPT_IN`, with no attributes being stable.

**AOB-28 (MUST NOT, L3).** The adapter MUST NOT export anything the audit cannot store (`AOB-14`) or any
confirmation token (`AOB-16`). Telemetry crosses the deployment boundary and can have a different retention
policy.

## 9. Baggage

**AOB-29 (MUST, L3).** Baggage MUST carry only opaque identifiers for the action, tenant and scenario.
Recipients cannot infer the work, ownership or permissions from an identifier.

**AOB-30 (MUST NOT, L3).** Implementations MUST NOT put personal data, tool argument values, a confirmation
token or any part of one in baggage. Baggage propagates to outgoing calls.

**AOB-31 (MUST, L3).** The implementation contract MUST enforce the W3C limits of 64 members and 8192 total
bytes. Exceeding either limit MUST produce a typed error (document `09`). Silent truncation loses
correlation.

## 10. JSON Canonicalization (RFC 8785)

Canonicalization is the only revision point where two independent implementations must match
**byte-by-byte**: it depends on the descriptor digest (`02_tool-contract-profile.md`), the argument hash,
and the idempotency key (document `09`), the hash chain input (`ALC-36`), and the golden comparison of the
corpus (document `11`). Therefore, each invariant below is a separate rule: the formulation
"canonicalization according to RFC 8785" without a list of invariants is not checked by the vector and
differs exactly in the places where the implementations of the languages differ by default.

**AOB-32 (MUST, L1).** The canonical form for JSON MUST be
[RFC 8785 (JCS)](https://www.rfc-editor.org/rfc/rfc8785). The revision has one canonical form. This rule is
level L1, because idempotency keys and descriptor digests depend on it.

**AOB-33 (MUST, L1).** Object keys MUST be sorted lexicographically by unsigned UTF-16 code units,
independent of locale or collation. A shorter key precedes one that extends it. This rule is level L1,
because key order affects digest bytes.

**AOB-34 (MUST, L1).** A key containing a non-BMP code point MUST be compared by its surrogate pairs.
Code-point ordering differs for such keys. This rule is level L1, because this cross-language difference
needs an executable vector.

**AOB-35 (MUST, L1).** Numbers MUST use ECMAScript `Number::toString` serialization. Integers have no
trailing fractional part or insignificant zeros, and numbers outside the fixed-notation range use
exponential notation. This rule is level L1, because alternative number spellings change the canonical
bytes.

**AOB-36 (MUST, L1).** Canonicalization MUST reject `NaN` and infinities with a typed error (document `09`)
and MUST NOT substitute `null` or a string. This rule is level L1, because substitution produces a
misleading digest.

Canonicalization accepts at most 512 nested JSON containers, counting the root array or object as one. For a
deeper value or JSON text, implementations MUST raise `agentools.validation.canonicalization_failed` before
descending into that container.

**AOB-37 (MUST, L1).** Canonicalization MUST reject objects with duplicate keys and MUST NOT apply a
last-key-wins rule. This rule is level L1, because parsers can select different values from identical input.

**AOB-38 (MUST NOT, L1).** Canonicalization MUST NOT apply Unicode normalization to keys or string values.
Serialize each string as received. This rule is level L1, because normalization changes the input bytes.

**AOB-39 (MUST, L1).** Strings MUST escape `"` as `\"` and `\` as `\\`. Use `\b`, `\t`, `\n`, `\f` and `\r`
for U+0008, U+0009, U+000A, U+000C and U+000D respectively. Use `\u00hh` with lowercase hexadecimal digits
for other U+0000–U+001F controls. Write all remaining code points as unescaped UTF-8. This rule is level L1,
because the choice of escape affects the bytes.

**AOB-40 (MUST, L1).** Arrays MUST preserve element order. Literals MUST be written as `null`, `true` and
`false`. Canonical tokens MUST NOT be separated by spaces, line breaks or indentation. This rule is level
L1, because serializer formatting would otherwise affect digests.

**AOB-41 (MUST, L1).** Canonicalization MUST produce UTF-8 bytes without a byte order mark. This rule is
level L1, because a byte order mark changes the digest.

**AOB-42 (MUST, L1).** Conformance MUST be verified by byte equality of the canonical result for a specified
input. Implementations choose their own library. This rule is level L1, because both SDKs must be able to
execute the vector.

**AOB-43 (MUST, L1).** The revision corpus author MUST include the official RFC 8785 test vectors and a
separate vector with non-BMP keys (`AOB-34`). This rule is level L1, because the core claim covers
cross-language key ordering.

**AOB-44 (MUST, L1).** A revision golden file MUST store the canonical form as UTF-8 without a byte order
mark, with `LF` line endings and exactly one trailing newline. Document `11` specifies two-stage comparison
and fixture versioning. This rule is level L1, because golden serialization must reproduce the canonical
result consistently.

## 11. Schemas and Examples

`schema/audit-event.json` defines an audit event and contains a list of audit types and the format of the
trace correlation block. The envelope is connected via a **link** to `schema/lifecycle-event.json`: the
schema for the audit envelope does not define its own field definitions, but rather lists their composition,
stating that the audit record uses the same envelope (`AOB-1`). The derived, closed variant resides in
`schema/authoring/` and is generated by `tools/close_schema.py`.

Example 1 – The policy verdict for calling the `write` instrument: the gate requires a class of effect, and
the write explains the justification (`AOB-9`).

```json
// example: audit-event.json
{
  "event_id": "ev-4c8d-0003",
  "action_id": "act-4c8d",
  "seq": 3,
  "expected_prev_seq": 2,
  "ts": "2026-09-11T07:41:19.204Z",
  "actor": { "type": "system", "id": "runtime-policy" },
  "kind": "audit.policy_evaluated",
  "event_version": 1,
  "spec_rev": "v1",
  "payload": {
    "tool_name": "fina_payment_send",
    "side_effect": "irreversible",
    "verdict": "ask"
  }
}
```

Example 2 – Cost of recorded call model: a whole number in minor units with the currency code and version of
the price table, the correlation block is stored in `payload` (`AOB-10`, `AOB-15`, `AOB-17`).

```json
// example: audit-event.json
{
  "event_id": "ev-4c8d-0004",
  "action_id": "act-4c8d",
  "seq": 4,
  "expected_prev_seq": 3,
  "ts": "2026-09-11T07:41:23.870Z",
  "actor": { "type": "agent", "id": "agent-fina-1" },
  "kind": "audit.cost_recorded",
  "event_version": 1,
  "spec_rev": "v1",
  "payload": {
    "tokens_in": 4180,
    "tokens_out": 512,
    "amount_minor": 1240,
    "currency": "RUB",
    "price_table_version": "2026-09-01",
    "trace": {
      "trace_id": "4bf92f3577b34da6a3ce929d0e0e4736",
      "span_id": "00f067aa0ba902b7"
    }
  }
}
```

Example 3 – The outcome of the scenario run, which is halted due to a compensation failure: the record for
the outcome of the run exists only here (`AOB-12`, `SCN-27`, `SCN-28`).

```json
// example: audit-event.json
{
  "event_id": "ev-4c8d-0011",
  "action_id": "act-4c8d",
  "seq": 11,
  "expected_prev_seq": 10,
  "ts": "2026-09-11T07:44:02.501Z",
  "actor": { "type": "system", "id": "runtime-scenario" },
  "kind": "audit.scenario_run_finished",
  "event_version": 1,
  "spec_rev": "v1",
  "payload": {
    "scenario_id": "fina.month_close",
    "outcome": "COMPENSATION_FAILED",
    "stopped_at_step_id": "post_ledger_entry"
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §H1 (own audit scheme, separate export adapter) | AOB-1, AOB-2, AOB-5, AOB-6, AOB-7, AOB-25, AOB-26, AOB-27, AOB-28 |
| §H2 (long gate does not hold span) | AOB-20, AOB-21, AOB-22 |
| §H3 (Correlation field, not dependency) | AOB-17, AOB-18, AOB-19 |
| §H4 (we calculate the cost ourselves) | AOB-10, AOB-23, AOB-24 |
| §H5 (baggage contains only opaque identifiers) | AOB-29, AOB-30, AOB-31 |
| §D4 (Canonicalization – JCS, CBOR rejected) | AOB-32, AOB-33, AOB-34, AOB-35, AOB-36, AOB-37, AOB-38, AOB-39, AOB-40, AOB-41, AOB-42, AOB-43 |
| §C7 (The hash chain input is canonicalized according to the order specified in this document) | AOB-32, AOB-41 |
| §E2 (Open enumerations: types of audit events) | AOB-6, AOB-8 |
| §E6 (The mechanism without a consumer is not introduced: an audit without the manufacturer) | AOB-5, AOB-7 |
| §I4 (boundary: the sole holder of the consent and token) | AOB-5, AOB-16, AOB-28 |
| §J7 (canonical representation of the golden file: serialization) | AOB-44 |
| §E3 (must-ignore: state transition not visible in the state transition table) | AOB-3, AOB-4, AOB-8 |
| Audit Composition and Masking of Personal Data | AOB-9, AOB-11, AOB-12, AOB-13, AOB-14, AOB-15 |


### Clarification of payload validation at the storage boundary (2026-10-08)

The storage and exporter use a single validation check for allowed fields and types before writing or
exporting. Nested arbitrary objects and arrays are not allowed with field names that include the `_id` and
`_digest` suffixes, as these values must be non-empty strings. The `trace` field only allows the required
`trace_id` and the optional `span_id` in the hexadecimal format specified in the schema. All known `audit.*`
event fields from the table above are required and are also validated when writing directly to EventStore.
For `COMPENSATION_FAILED`, the `stopped_at_step_id` field is required.

The range of integer audit values is limited to the exact JSON/binary64 range
`[-9007199254740991, 9007199254740991]` (non-negative counters start from zero). This prevents rounding of
monetary values and counters during JCS canonicalization.

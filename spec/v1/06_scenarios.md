# 06 — Scenarios: Scenario as Data, Expression Language, Limits, and Compensations

> Specification revision: `v1` (contents and status — `README.md`). The basis for the wire protocol is the MCP
> revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary,
> and conformance levels are defined in `00_overview.md`; the lifecycle and transition table are in
> `03_action-lifecycle.md`; the confirmation gate is in `04_confirmation.md`; and clarifications are in
> `05_clarification-mrtr.md`. The grammar of the expression language is defined in `schema/expression.md`.
> Normative keywords are defined according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document specifies a **scenario** – a declarative sequence of steps that two independent runtimes must
interpret identically, and the **expression language** used to describe the step's condition and arguments.
The focus here is on reproducibility, not the convenience of scenario authors. A scenario is data, and
anything that makes its execution predictable must be expressed within the data itself, rather than in the
behavior of a specific runtime.

The three solutions define the document's structure and are based on facts, not preferences. The language of
expressions is proprietary and closed: the only mature candidate with a common set of features has partial
implementations in both Dart, and importing would introduce drift in the language specification itself. The
expression compilation mode is prohibited by the standard, not just as a recommendation: the vulnerability
`CVE-2026-54133` (CVSS 9.3) arose specifically from the compiling mode of the calculator, and the same class
of vulnerability exists in `CVE-2026-1615`. Quantitative limits are mandatory because the lack of dynamic
execution does not prevent service denial through deep recursion and large collections, and none of the
languages investigated have default limits.
RAG: ✅ 2026-07-26 — R-11 §8: Both CEL implementations in the Dart part are partially compliant with the PHP implementation; `CVE-2026-54133` in `jmespath.php` from the `CompilerRuntime` mode, is analogous to `CVE-2026-1615`; none of the tested languages have default limits; compensation as a first-class primitive is absent in CNCF Serverless Workflow 1.0.3, AWS ASL, and Argo; the only normative model is BPMN (only successfully completed activities are compensated, in reverse order).

The default document level is `L2` (`00_overview.md` §4); there are no declared deviations. The document
artifacts are `schema/scenario.json` and `schema/expression.md`.

---

## 1. Document Boundaries

The document defines the form and steps of the scenario, failure paths, expression language, and its limits,
compensation, and the outcome of the run. It **does not** normalize: the lifecycle of a single action and
the transition table (document `03`), the gate before writing (document `04`), clarifications and their
binding (document `05`), long operations and tasks (document `07`), the idempotency of the call and error
codes (document `09`), or the implementation of the calculator (SDK phases).

Navigation that bypasses the direct path – collection, filtering, and selection – is not introduced into
revision `v1`: an extension point without a consumer is prohibited (`00_overview.md`, `OVR-5`). The
candidate for this role, identified by the investigation, will be introduced along with the first scenario
for which it is actually needed, rather than being introduced in advance.

## 2. Scenario and Steps

**SCN-1 (MUST, L2).** A scenario MUST be data: a sequence whose list positions alone specify step order. The
revision defines no next-step field, priority or weight that could conflict with that order.

**SCN-2 (MUST, L2).** Each scenario step MUST be an action under document `03`, with its own journal,
lifecycle and identity. The scenario has no second journal or separate step-state store. Derive run state
from the step journals.

**SCN-3 (MUST, L2).** The step identifier MUST be unique within the scenario and MUST address the step's
result in expressions. The revision defines no separate result alias.

**SCN-4 (MUST NOT, L2).** The scenario author MUST NOT include executable code, a host-language template or
a reference to an external behavior file. Scenario behavior uses the declared fields and expression
language. New behavior is introduced through a new tool.

**SCN-5 (MUST, L2).** A scenario MUST identify the revision governing its interpretation (`00_overview.md`,
`OVR-23`). A runtime encountering a different revision MUST refuse to execute the scenario.

## 3. Step-by-Step Failure Routes

**SCN-6 (MUST, L2).** The implementation MUST distinguish semantic failure (the tool ran and refused for a
domain reason) from technical failure (execution or evaluation did not complete). The failure class MUST
select `on_semantic_fail` or `on_technical_fail` respectively. A shared route would erase the distinction
between domain refusal and retryable execution issues.

**SCN-7 (MUST, L2).** Failure routing MUST select one of the closed set `abort`, `retry` and `continue`.
Adding an outcome is intentionally breaking and requires a new dated revision following the `00_overview.md`
`OVR-24` deprecation window.

**SCN-8 (MUST, L2).** A `retry` route MUST specify a finite attempt limit. Each retry MUST use the original
call's idempotency key (document `09`). A fresh key represents a second call and can duplicate a write.

**SCN-9 (MUST NOT, L2).** The scenario author MUST NOT route failure to an arbitrary step and MUST NOT jump
back to a previously executed step. Execution follows a chain, checked statically before the first call.
Cycles would make step budgeting and compensation order indeterminate.

**SCN-10 (MUST, L2).** Exhausting `retry` MUST have the effect of `abort` for the same failure class. The
runtime cannot silently turn exhausted retries into `continue`.

**SCN-11 (MUST, L2).** The `continue` route MUST record the failure in the step's journal. The failed step's
result MUST remain absent from expressions and behave like a reference to an unexecuted step
(`schema/expression.md` §2). This distinguishes failure from returning an empty value.

## 4. Expression Language

**SCN-12 (MUST, L2).** Expressions MUST be used only in the `when` condition and the values of `input_map`,
including compensation mappings. A `when` expression MUST return a boolean. A mapping can return any
language value.

**SCN-13 (MUST, L2).** Implementations MUST use the expression grammar in `schema/expression.md`. That file
MUST be the sole definition of the grammar. Its productions, precedence table, type semantics, closed
evaluation-error list and checkpoint table are normative under this rule. Other revision documents cannot
restate the grammar in prose, for the same reason `00_overview.md` `OVR-16` prohibits duplicate
enumerations.

**SCN-14 (MUST, L2).** The evaluator MUST be a pure traversal of the parse tree. An implementation MUST NOT
compile an expression to host-language code, MUST NOT invoke the host's dynamic execution facilities and
MUST NOT cache an executable form. The vulnerability cited in the design research (severity 9.3) involved a
compiling evaluator.

**SCN-15 (MUST, L2).** The parser MUST reject constructs outside the grammar as syntax errors before
evaluation, including calls other than `missing`, indexing and arithmetic. The corpus checks the observable
rejection required by `SCN-14` (`schema/expression.md`, E15).

## 5. Computational Limits

The limits are set conservatively: there is no data available on typical sizes of expressions and
collections as of the revision date, and no surveyed default value language publishes such information.
Therefore, each value below includes the phrase "to be reviewed based on P6 phase data" – it is a contract,
not an assumption, but a contract with a specified review date.

**SCN-16 (MUST, L2).** Expression nesting depth MUST be at most **32**. Exceeding it is an evaluation error.
Conformance measurements inform subsequent revisions of this bound.

**SCN-17 (MUST, L2).** Expression length MUST be at most **512** Unicode code points. Count code points
independently of UTF-8 byte length. Conformance measurements inform subsequent revisions of this bound.

**SCN-18 (MUST, L2).** A collection dereferenced by an expression or copied by an argument mapping MUST
contain at most **1000** elements. Exceeding the bound is an evaluation error, including for a simple path
read that materializes the collection. Conformance measurements inform subsequent revisions of this bound.

**SCN-19 (MUST, L2).** The evaluation budget for one expression MUST be measured in visited parse-tree nodes
and MUST be at most **10000** visits. The deterministic order in `schema/expression.md` §3 makes that count
reproducible across runtimes and machines. Conformance measurements inform subsequent revisions of this
bound.

**SCN-20 (MUST, L2).** One scenario run MUST execute at most **64** steps, including `retry` attempts and
compensations. Conformance measurements inform subsequent revisions of this bound.

**SCN-21 (MUST, L2).** Exceeding any limit MUST produce a typed technical step failure (document `09`) and
MUST route through `on_technical_fail`. The runtime cannot silently truncate results, disconnect or
terminate without recording the failure.

**SCN-22 (MUST, L2).** A runtime MAY tighten a limit and MUST NOT relax it. The conformance report MUST
publish the effective limits (document `11`) so consumers can assess portability.

## 6. Compensation

**SCN-23 (MUST, L2).** Compensation MUST be declared in flat fields on the step itself. Derive the set of
compensatable steps from those declarations. No separate list is maintained.

**SCN-24 (MUST, L2).** Compensation MUST run only for successful steps, in reverse execution order. This
undoes dependent work before its dependencies and excludes steps that failed or never started.

**SCN-25 (MUST, L2).** A compensation MUST be idempotent and MUST reuse its own idempotency key on retry
(document `09`). Recovery after an executor failure must not undo the same effect twice.

**SCN-26 (MUST, L2).** A compensation failure MUST produce the run outcome `COMPENSATION_FAILED`, distinct
from `FAILED`. The latter means the intended result was not achieved. The former means a completed effect
could not be undone and requires human attention.

**SCN-27 (MUST, L2).** A compensation failure MUST stop the unwind and MUST record the identifier of the
step where it stopped. The runtime cannot continue unwinding the remaining steps silently.

**SCN-28 (MUST, L2).** A scenario run MUST have one of four closed outcomes: `COMPLETED`, `FAILED`,
`COMPENSATED` or `COMPENSATION_FAILED`.

**SCN-29 (MUST NOT, L2).** An implementation MUST NOT treat a scenario run outcome as an action state.
Scenarios add no states to `03_action-lifecycle.md` `ALC-11` and no action transitions (`ALC-14` does not
apply). Run outcomes use uppercase and action states use lowercase.

## 7. Boundaries with the Gateway and Clarifications

**SCN-30 (MUST, L2).** An input-required result MUST be handled under document `05` and MUST NOT count as
either class of step failure. Clarification continues the call. A gate requirement at a step is handled
under document `04` and likewise does not constitute a failure.

## 8. Schemas and Examples

`schema/scenario.json` describes the scenario and contains the private lists of route failures and run
outcomes; the arguments are intentionally left open – their composition is determined by the `inputSchema`
of the calling tool, not this schema. `schema/expression.md` is the sole grammar file (`SCN-13`). The
private variant of the schema resides in `schema/authoring/` and is generated by `tools/close_schema.py`.

Example 1 – Linear scenario: The second step is executed based on a condition and reads the result of the
first step (`SCN-1`, `SCN-3`, `SCN-12`).

```json
// example: scenario.json
{
  "scenario_id": "invoice_intake",
  "title": "Receive an invoice, parse the attachment and create a draft",
  "spec_rev": "v1",
  "steps": [
    {
      "id": "extract",
      "tool": "fina_document_extract",
      "input_map": {
        "document_id": "$ctx.document_id"
      },
      "on_technical_fail": {
        "action": "retry",
        "attempts": 3
      }
    },
    {
      "id": "draft",
      "tool": "fina_invoice_draft",
      "when": "!missing($steps.extract.total_minor) && $steps.extract.currency == \"RUB\"",
      "input_map": {
        "counterparty_id": "$steps.extract.counterparty_id",
        "amount_minor": "$steps.extract.total_minor"
      },
      "on_semantic_fail": {
        "action": "abort"
      }
    }
  ]
}
```

Example 2 – The compensation scenario: the reserve is cancelled if the subsequent transmission fails; the
reversal proceeds in reverse order and only for successfully completed steps (`SCN-23`, `SCN-24`).

```json
// example: scenario.json
{
  "scenario_id": "payment_send",
  "title": "Send a payment with reserved funds",
  "spec_rev": "v1",
  "steps": [
    {
      "id": "reserve",
      "tool": "fina_funds_reserve",
      "input_map": {
        "account_id": "$ctx.account_id",
        "amount_minor": "$ctx.amount_minor"
      },
      "compensate": {
        "tool": "fina_funds_release",
        "input_map": {
          "reservation_id": "$steps.reserve.reservation_id"
        }
      }
    },
    {
      "id": "send",
      "tool": "fina_payment_send",
      "input_map": {
        "reservation_id": "$steps.reserve.reservation_id",
        "counterparty_id": "$ctx.counterparty_id"
      },
      "on_technical_fail": {
        "action": "abort"
      },
      "on_semantic_fail": {
        "action": "abort"
      }
    }
  ]
}
```

Example 3 – Scenario rejected on the first call: The condition in the second step contains a call that does
not exist in the language, and the expression parsing results in a syntax error (`SCN-15`,
`schema/expression.md` line E15). The scenario document itself conforms to the schema – the expression is
rejected, not the form.

```json
// example: scenario.json
{
  "scenario_id": "rejected_expression",
  "title": "Rejected expression with a call outside the grammar",
  "spec_rev": "v1",
  "steps": [
    {
      "id": "extract",
      "tool": "fina_document_extract",
      "input_map": {
        "document_id": "$ctx.document_id"
      }
    },
    {
      "id": "draft",
      "tool": "fina_invoice_draft",
      "when": "$ctx.tenant == exec(\"id\")",
      "input_map": {
        "counterparty_id": "$steps.extract.counterparty_id"
      },
      "on_technical_fail": {
        "action": "abort"
      }
    }
  ]
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §F1 (proprietary expression grammar) | SCN-12, SCN-13, SCN-15 |
| §F2 (only for parsing tree traversal; compilation mode is prohibited) | SCN-14, SCN-15 |
| §F3 (Computational limits – part of the contract) | SCN-16, SCN-17, SCN-18, SCN-19, SCN-20, SCN-21, SCN-22 |
| §F4 (saga: compensation registry, reverse order, `COMPENSATION_FAILED`) | SCN-23, SCN-24, SCN-25, SCN-26, SCN-27, SCN-28, SCN-29 |
| §E6 (Navigation is more complex than a direct path, requiring user input) | SCN-4 |
| D10 (expression language: two roots, `missing`, without execution) | SCN-13, SCN-14 |
| D11 (step-by-step failure routes; `goto` and loops are prohibited) | SCN-6, SCN-7, SCN-8, SCN-9, SCN-10, SCN-11 |
| The scenario as data and its boundary with documents `03`, `04`, `05` | SCN-1, SCN-2, SCN-3, SCN-5, SCN-29, SCN-30 |


### Launch Identity and SDK Keys (2026-10-08)

The SDK accepts an optional `runId`: the caller should store this value before execution and pass it on
during subsequent executions of the same run. A new logical run will receive a new identifier; if the
`runId` parameter is not provided, the SDK will generate a random identifier for a single `run`. This does
not guarantee resumption after a process restart without a saved `runId`.

The step key is calculated as `at1:` and the SHA-256 hash of the JCS array
`[runId, scenario_id, step_id, operation]`, where `operation` is either `execute` or `compensate`. Repeats
use the same key; compensation has a separate key. Compensation calculates an `input_map` with the original
run context and accumulated results. An error in calculating or calling compensation results in the rollback
completing with the outcome `COMPENSATION_FAILED` and the ID of the stopped step.

For backward compatibility, `run` retains the key derivation for a typed `IdempotencyKey runKey`. For each
element in `["agentools.scenario-step-key.v1", runKey.value, scenario_id, step_id, role]`, encode its UTF-8
byte length, `:`, its value and `,`. The `role` is `step` or `compensation`. Compute SHA-256 over these
bytes, encode the digest as unpadded base64url and prepend `at1:`. An arbitrary string `runId` selects the
JCS scheme above (PHP `run`, Dart `runWithId`). Retries must preserve the identity type and derivation
scheme to reuse the same call keys.

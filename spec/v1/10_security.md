# 10 – Security: Token forwarding prohibition, isolated path for untrusted arguments, three-party principal model

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, as recorded by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions,
> glossary, and conformance levels are defined in `00_overview.md`; the descriptor, `descriptor_digest`, and
> argument origin label are defined in `02_tool-contract-profile.md`; the event envelope and record subject
> are defined in `03_action-lifecycle.md`; the gate, confirmation token, and decision audit are defined in
> `04_confirmation.md`; and the categories and failure codes are defined in `09_idempotency-errors.md`.
> Normative keywords are defined according to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document specifies the **contractual safety requirements**: what the implementation must reject, how
untrusted content must behave, and which principals must be distinguishable in the agent's action record.

The document's specifications are based on three facts: First, both implementations are architectural
intermediaries to lower-level APIs, meaning they occupy precisely the position where authorization
delegation occurs – the prohibition of accepting foreign tokens is not a universal desire, but a property of
that position. Second, the mechanisms for delegating authority to an agent are not ratified, so it is
premature to fix a specific approval scheme; the principle of distinguishability between principals must
already exist – this is not a requirement of the delegation mechanism, but of provability of action. Third,
the pattern of separating privileged and quarantine models in the contract expresses exactly one thing – the
origin label of the content; isolation itself is a runtime property, and the document normalizes
**properties of the route**, not its structure.
RAG: ✅ 2026-07-26 — R-11 §11: The security protocol practice states that "MCP servers MUST NOT accept any tokens that were not explicitly issued for the MCP server" (token spoofing). OWASP MCP07 requires enforcement of the scope **on each call**, not on the session; the CaMeL pattern-based tool contract can only express the data origin tag with an isolated route. RFC 8693 Token Exchange and draft delegation for agents **are not yet ratified**, so it is premature to fix the claim scheme.

The document level is `L1` without any specified deviations (`00_overview.md` §4). The document does not
introduce its own schemas: the rules refer to schemas from documents `02`, `03` and `04`, and to the
document listing `09`.

---

## 1. Document Boundaries

The document mandates the prohibition of accepting tokens issued by entities other than ourselves, specifies
the properties of an isolated content route with untrusted origin, and requires the distinct identification
of three principals in the agent's action record.

It **does not** normalize: the gate mechanism, the token confirmation composition, the four rejection
criteria, and the audit record of the decision (document `04` is the sole carrier; the actual document
references its markers and does not re-define them), the descriptor composition, and the origin label itself
(documents `02`, `TLP-24`/`TLP-25`), the event envelope and the recording subject (document `03`, `ALC-5`,
`ALC-8`), the listing of rejection codes and categories (document `09`), the product rights model and the
runtime isolation device (runtime and SDK), and the delegation approval scheme (section 6 – a clear
boundary).

The obligation to **redirect** the call via a dedicated route is specified by rule `TLP-25` at level `L3`
within the tool profile. Section 3 rules **define** the properties of such a route and apply universally
where the obligation is declared; the document does not introduce a second declaration of the obligation.

## 2. Token Forwarding Prohibition

**SEC-1 (MUST NOT, L1).** Implementations MUST NOT accept an access token issued for another recipient or
derive any permissions from it.

**SEC-2 (MUST, L1).** An access token MUST be considered issued for another recipient if any of the
following conditions holds. The list MUST be closed.

1. The token’s declared audience does not identify this resource.
2. A token issued for a downstream API was presented for forwarding.
3. The issuer is outside the implementation’s trusted set.
4. The implementation cannot verify the token’s signature or integrity.
5. The credential presented is a confirmation token for a proposal (`04_confirmation.md`).

**SEC-3 (MUST, L1).** A rejection under `SEC-1` MUST return a tool execution error in category `permission`
(`09_idempotency-errors.md`). It MUST be distinguishable from the four commit failures in `CNF-18` through
`CNF-21`.

**SEC-4 (MUST NOT, L1).** Implementations MUST NOT forward an incoming token to a downstream peer as their
own credential. A downstream API call MUST use a credential whose declared audience includes that peer.

**SEC-5 (MUST NOT, L1).** Implementations MUST NOT accept a token obtained from a call argument, tool result
content or text that passed through the model. Those channels carry data supplied by their authors.

**SEC-6 (MUST NOT, L1).** Implementations MUST NOT use a confirmation token as an access token or vice
versa. A confirmation token covers a proposal and is consumed on presentation (`CNF-16`). An access token
covers a principal and has its own lifetime.

## 3. Isolated Path for Untrusted Content

**SEC-7 (MUST, L1).** Argument content marked as untrusted (`TLP-24`) MUST remain data throughout
processing. The implementation MUST ensure that content cannot select a tool or supply arguments to a
privileged call without a confirmation gate.

**SEC-8 (MUST NOT, L1).** Implementations MUST NOT interpret marked content as instructions to change the
action plan, cancel or weaken a gate, switch tools or trust other content.

**SEC-9 (MUST, L1).** The untrusted-origin label MUST propagate to derived values, including substrings,
parsed fields, transformed values and expressions computed from marked content.

**SEC-10 (MUST NOT, L1).** Implementations MUST NOT clear the label because of successful schema validation,
sanitization, escaping or length checks. A valid shape does not establish trusted provenance.

**SEC-11 (MUST NOT, L1).** Marked content MUST NOT reach an `irreversible` tool without passing a
confirmation gate. Deployment policy MUST NOT waive this requirement (`OVR-20`).

**SEC-12 (MUST, L1).** The isolated route MUST be observable. The implementation MUST record the argument's
untrusted origin in the call journal entry's `payload`. The envelope remains closed under `ALC-5`.

## 4. The Triad of Principals

**SEC-13 (MUST, L1).** An agent action's journal entry MUST distinguish the end user on whose behalf the
agent acts, the agent as a principal in its own right, and the authority scoped to the individual call.

**SEC-14 (MUST, L1).** The three elements MUST be recorded as follows. The envelope's `actor` has kind
`agent` (`ALC-8`). The end user and call scope are fields in the record's `payload`. The owning document
defines the payload. This rule adds no envelope field (`ALC-5`) or schema.

**SEC-15 (MUST NOT, L1).** Implementations MUST NOT collapse the three elements into a single subject, infer
the end user from the agent identifier or substitute a runtime service account for the end user.

**SEC-16 (MUST, L1).** The scope MUST apply to the individual tool call and MUST be recorded with it.
Session, connection and agent lifetimes are too broad to establish authority for an individual call.
RAG: ✅ 2026-07-26 – R-11 §11: OWASP MCP07 requires per-tool scope enforcement for each call, not on a session.

**SEC-17 (MUST NOT, L1).** Revision authors MUST NOT prescribe a claim schema for delegation to agents. The
contract requires distinguishable principals and a recorded per-call scope. The implementation chooses how
to obtain authority, as described in section 6.

## 5. Boundary with Decision Audit

**SEC-18 (MUST NOT, L1).** Implementations MUST NOT introduce a second record of action consent. Only the
decision audit in the journal carries that fact (`CNF-40`, `CNF-41`).

**SEC-19 (MUST NOT, L1).** Implementations MUST NOT treat a decision audit record as proof of the
principal's current authority to commit. It establishes who consented to what. Authorization is checked
independently in each phase (`CNF-35`).

## 6. Alignment with OWASP Top 10 and Boundaries

This document outlines the scope and limitations of the proposed solution, specifically its alignment with the OWASP Top 10 vulnerabilities and the boundaries within which it is applicable.

The section is informative: it explains against which well-known risk class the rule applies, and the rule
itself does not have normative force. The external list of risks is versioned separately from the revision,
and changes to it do not affect any of the rules above.

| Risk | Revision control | Rule |
|:--|:--|:--|
| MCP03 — poisoning and description replacement | descriptor digest and verification during application, separate error class for discrepancies | `TLP-19`, `TLP-22`, `TLP-23` |
| MCP07 — Insufficient Authentication and Authorization | Restriction of foreign tokens, scope limited to specific calls, independent verification of permissions in both phases | `SEC-1`…`SEC-6`, `SEC-16`, `CNF-35` |
| MCP08 — Lack of audit and telemetry | The log as the single source of truth, the hash chain, and the audit composition without personal data | `ALC-1`, `ALC-35`, `AOB-14` |
| Delegation of Authority via an Intermediary | Prohibiting the acceptance and forwarding of tokens issued for use by others | `SEC-1`, `SEC-4` |
| Injection via tool result | Origin label, isolated path, prohibition of interpreting content as instructions | `TLP-24`, `SEC-7`…`SEC-11` |

Delegation claim shape is outside this revision (`SEC-17`). The contract identifies principals and their
scope. The deployment supplies its own roles, inheritance and administration. The runtime chooses how
to isolate untrusted content, for example with a sandbox or separate executor. Section 9 of
`00_overview.md` defines the boundary for journal retention, physical storage and access.

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §I1 (Token forwarding prohibition) | SEC-1, SEC-2, SEC-3, SEC-4, SEC-5, SEC-6 |
| §I2 (Argument Origin Tag: Properties of an Isolated Route) | SEC-7, SEC-8, SEC-9, SEC-10, SEC-11, SEC-12 |
| §I3 (Distinguishable principals in the audit record, without defining a claim scheme) | SEC-13, SEC-14, SEC-15, SEC-16, SEC-17 |
| §I4 (The only evidence of consent – a link, not a re-declaration) | SEC-18, SEC-19 |

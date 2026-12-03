# 02 — Tool Contract Profile: Tool profile, descriptor digest, schema hygiene

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary, and
> conformance levels are defined in `00_overview.md`; the vendor prefix, base `$id`, and the unique data key
> are defined in `01_extension-identity.md`. Key words related to normative requirements are defined according
> to [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

This profile specifies MCP tool names, descriptor fields, extension metadata, descriptor digests and
schema authoring conventions. Both SDKs use these rules to interpret descriptors and detect substitutions.

The default document level is `L1` (`00_overview.md` §4). The specified deviation is exactly one: the origin
label for the argument is `L3`. The schemas for the document are `schema/tool-descriptor.json` and
`schema/side-effect.json`.

---

## 1. Basis: MCP Tool Descriptor

**TLP-1 (MUST, L1).** An AgenTools tool MUST be a valid MCP tool for the pinned revision. The protocol
defines `name`, `title`, `description`, `inputSchema`, `outputSchema` and `annotations`. The profile
restricts their use (§§2–3) and adds metadata at the extension point (§4).

**TLP-2 (MUST, L1).** An AgenTools tool descriptor MUST contain `name`, `description`, `inputSchema` and
`_meta["dev.agentools/action"]`. The actionable `description` has exactly four nonempty lines in this order:
`Purpose: <purpose>`, `Call when: <invocation conditions>`,
`Required arguments: <required argument names or none>`, and `Example: <example call>`. A tool without the
extension block is an ordinary MCP tool and falls outside this profile.

This form checks for the presence of four operational components, but does not claim that the description is
effective for a specific model. Model quality is measured separately in P10.6.

**TLP-3 (SHOULD, L1).** The tool author SHOULD supply a human-readable `title` for display. The tool's
`name` serves as its programmatic address.

**TLP-4 (SHOULD, L1).** The tool author SHOULD declare an `outputSchema` for results consumed by programs or
rendered in a UI, so previews and projections have a declared shape.

**TLP-5 (MUST, L1).** An implementation that declares an `outputSchema` MUST return a structured result
conforming to it. A mismatch is an implementation error.

**TLP-6 (MUST NOT, L1).** The tool author MUST NOT add top-level descriptor fields outside the protocol.
Extensions belong under the `dev.agentools/action` data key in `_meta` (`01_extension-identity.md`,
`EXT-7`). Peers without the extension can still process the MCP descriptor.

## 2. Tool Name

**TLP-7 (MUST, L1).** Within a tool catalog, `name` MUST match `^[a-z][a-z0-9]*(_[a-z0-9]+)+$`, be at most
64 characters long and MUST be unique. This grammar excludes leading, trailing or consecutive underscores
and characters outside `[a-z0-9_]`.

**TLP-8 (SHOULD, L1).** The tool author SHOULD use `{module}_{resource}_{verb}`, for example
`crm_report_create`. The module prefix separates namespaces. The order of `resource` and `verb` is a
recommendation, so established names such as `resto_open_shift` are valid.

## 3. Annotations as a Policy Signal

(`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`) – hints for untrusted servers. The
AgenTools loop has its own set of tools, and the profile raises them to the policy signal without making
them a second carrier of the effect.

**TLP-9 (MUST, L1).** The tool author MUST explicitly declare all four annotations. Relying on conservative
defaults is prohibited. Explicit values let the catalog check them and let vectors detect differences
between implementations.

**TLP-10 (MUST, L1).** Annotations MUST agree with the effect class according to the table below. The
catalog rejects an inconsistent descriptor before invocation.

| `side_effect` | `readOnlyHint` | `destructiveHint` |
|:--|:--|:--|
| `read` | `true` | `false` |
| `draft` | `false` | `false` |
| `write` | `false` | `false` |
| `irreversible` | `false` | `true` |

**TLP-11 (MUST NOT, L1).** An implementation MUST NOT infer a confirmation gate from annotations. Its sole
effect class is `side_effect` (`00_overview.md`, `OVR-21`), which determines the gate under `00_overview.md`
§6. Annotations provide hints to the UI and catalog.

## 4. The `_meta["dev.agentools/action"]` Descriptor

**TLP-12 (MUST, L1).** The descriptor extension block MUST include `side_effect`. Its other fields,
`confirmation`, `idempotent_commit`, `permissions_hint` and `content_origin`, are optional as specified
below. A field is profile data only if it appears here or another document in this revision introduces it
with a rule.

**TLP-13 (MUST NOT, L1).** An implementation MUST NOT interpret an unknown `side_effect` as a weaker class.
An unknown value requires a gate (`00_overview.md`, `OVR-19`), including when a `read` would have proceeded
without one.

**TLP-14 (MAY, L1).** The tool author MAY set `confirmation` explicitly to strengthen the gate policy
derived from `side_effect`. Weakening it is prohibited (`00_overview.md`, `OVR-20`). Document `04` defines
proposals, tokens, decisions and decision auditing.

**TLP-15 (SHOULD, L1).** The tool author SHOULD declare `idempotent_commit` for `write` and `irreversible`
tools so a retry can be distinguished from a new intent. Document `09` specifies the idempotency key and
deduplication states.

**TLP-16 (SHOULD, L1).** The tool author SHOULD declare `permissions_hint` as an informational list of
required permissions for the catalog. The runtime enforces authorization under document `10`.

**TLP-17 (MUST NOT, L1).** An adapter MUST NOT add a second representation of effect class to the
descriptor. Adapter-specific risk levels such as `stake` and `Tier` map to `side_effect` without weakening
the gate (`00_overview.md`, `OVR-21`).

## 5. `descriptor_digest` and the `descriptor_drift` error class

The official MCP registry verifies the server's namespace and **does not sign** the content of the
announcement: the responsibility for ensuring the immutability of the descriptor lies with a higher layer.
The countermeasure is explicitly named: creating a summary of the tool's description and comparing it with
the baseline value within the session.
RAG: ✅ 2026-07-26 – R-11 §11 (OWASP MCP03, Tool Poisoning and rug pull): Countermeasure: "Baseline tool description fingerprinting/hashing with session comparison"; The MCP registry does not sign `server.json`.

**TLP-18 (MUST, L1).** The descriptor digest input MUST be an object drawn from exactly five members:
`name`, `description`, `inputSchema`, `outputSchema`, and `extension`, the value of the
`dev.agentools/action` data key. Omit an optional member absent from the descriptor. Substituting `null` or
an empty object would change the bytes and is prohibited.

**TLP-19 (MUST, L1).** The implementation MUST compute `descriptor_digest` in order: construct the `TLP-18`
object, canonicalize it using JCS (RFC 8785, document `08`), then compute SHA-256 over its UTF-8 bytes. JCS
determines member order. The result matches `^sha-256:[0-9a-f]{64}$`. The only algorithm prefix in this
revision is `sha-256`. Changing algorithms requires a new revision.

**TLP-20 (MUST NOT, L1).** The implementation MUST NOT include inputs outside `TLP-18`, in particular
`title` and `annotations`. UI and policy changes to these fields do not change the invocation contract.

**TLP-21 (MUST, L1).** For the same descriptor, PHP and Dart implementations MUST produce a byte-identical
`descriptor_digest`. Verify this cross-language invariant against a golden value.

**TLP-22 (MUST, L1).** The implementation MUST compute `descriptor_digest` at preparation and check it at
commit. A mismatch MUST produce the distinct `descriptor_drift` error class. The proposal shown to the user
no longer describes the tool that would execute.

**TLP-23 (MUST NOT, L1).** The implementation MUST NOT substitute a generic authorization,
argument-validation or token-expiry error for `descriptor_drift`. The distinct class makes descriptor
substitution observable independently of routine refusals.

## 6. Argument Origin Tag

**TLP-24 (MAY, L3).** The tool author MAY declare argument content provenance in the extension block using
`content_origin`, for example `untrusted_external`. This is level `L3`, because provenance is the
contract-visible part of the privileged/quarantined model separation pattern. Isolation itself is a runtime
property. A core-level implementation can operate without it.

**TLP-25 (MUST, L3).** An implementation receiving an argument marked `untrusted_external` MUST route the
call through the isolation mechanism in document `10`. This is level `L3`, because the requirement applies
only when the `L3` marker in `TLP-24` is declared.

## 7. Schema Hygiene for Revisions

The rules in this section are intended for the **revision author** and are enforced by a linter, not by the
SDK's behavior. They apply to all revision schemas, not just those in this document.

**TLP-26 (MUST NOT, L1).** The revision author MUST NOT close a published schema. Published schemas under
`schema/**` permit neither `additionalProperties: false` nor `unevaluatedProperties`. Closing the wire
schema would make adding an optional field a breaking change and contradict must-ignore (`DR-01` §E3, §J9).

**TLP-27 (MUST, L1).** Schema closure MUST be confined to derived authoring schemas in
`schema/authoring/**`, generated by `tools/close_schema.py`. Manual edits to the closed schemas are
prohibited, to prevent drift from the open schemas.

**TLP-28 (MUST, L1).** An extensible enumeration MUST use `oneOf` with a `const` branch for each known value
and a `pattern` branch for extension values. A bare `enum` is permitted only for an intentionally closed set
whose expansion would be a breaking change.

**TLP-29 (MUST NOT, L1).** The revision author MUST NOT use `$dynamicRef`, `$dynamicAnchor`, `prefixItems`
or a network `$ref` in the revision schemas. The three target implementations do not preserve those advanced
semantics, and the protocol prohibits network references. Express recursion using an ordinary `$ref` to
`$defs`.

**TLP-30 (MUST, L1).** The revision author MUST use `patternProperties` only for inherently open keys, such
as extension maps, `_meta` and vendor namespaces. Use `properties` for known keys. This rule is conditional
on T-3 (`DR-02` §7). An owner decision to retain code generation would reopen this rule alone.

**TLP-31 (MUST, L1).** The revision author MUST represent a pair or tuple as an object with named fields,
for example `{algorithm, value}`. A fixed-length positional array loses meaning in generators and cannot
accommodate an additional field.

**TLP-32 (MUST, L1).** Authors MUST represent exact quantities, including money, counts and counters, as
integers in minor units. Examples, vectors and golden files prohibit exponent notation such as `1e3`. JCS
fixes serialization, and different spellings can give different input bytes for the same value.

**TLP-33 (MUST, L1).** The revision author MUST reject a schema with physical schema-node depth greater than
16. The root has depth `0` and counts as a subschema. Each traversal of a schema-bearing keyword adds one
edge and one subschema: map values under `$defs`, `definitions`, `properties`, `patternProperties`,
`dependentSchemas`; single schemas under `items`, `contains`, `not`, `if`, `then`, `else`,
`additionalProperties`, `unevaluatedProperties`, `propertyNames`, `contentSchema`; and array elements under
`allOf`, `anyOf`, `oneOf`, `prefixItems`.

**TLP-34 (MUST, L1).** The revision author MUST reject a schema with more than 256 physical subschemas.
Other keyword values, such as `description`, `examples` and arbitrary data, do not count. The physical count
does not dereference `$ref`. Separate rules reject network references and check offline resolution of local
references without traversing potentially cyclic graphs.

## 8. Schemas and Examples

`schema/tool-descriptor.json` defines the descriptor format, `schema/side-effect.json` defines the effect
classification, and both enumerations (`side_effect`, `confirmation`) reside in a single `$defs` node,
accessible via a link. The derived, closed variants are located in `schema/authoring/` and are generated by
`tools/close_schema.py`.

Example 1 – Read operation: A gate is not required; idempotency of the operation is not applicable (there
are no phases of the operation).

```json
// example: tool-descriptor.json
{
  "name": "crm_report_list",
  "title": "List work reports",
  "description": "Purpose: Returns one page of employee reports for a period.\nCall when: The user needs a read-only list of reports.\nRequired arguments: period\nExample: crm_report_list({\"period\":\"2026-07\"})",
  "inputSchema": {
    "type": "object",
    "properties": {
      "period": { "type": "string" },
      "cursor": { "type": "string" }
    }
  },
  "outputSchema": {
    "type": "object",
    "properties": {
      "items": { "type": "array" },
      "next_cursor": { "type": "string" }
    }
  },
  "annotations": {
    "readOnlyHint": true,
    "destructiveHint": false,
    "idempotentHint": true,
    "openWorldHint": false
  },
  "_meta": {
    "dev.agentools/action": {
      "side_effect": "read",
      "permissions_hint": ["crm.report.read"]
    }
  }
}
```

Example 2 – A tool with irreversible action: `destructiveHint` is consistent with the effect class
(`TLP-10`), `confirmation` is explicitly strengthened (`TLP-14`), idempotency of application is declared
(`TLP-15`), and the origin label of the argument (`TLP-24`) is specified.

```json
// example: tool-descriptor.json
{
  "name": "fina_payment_send",
  "title": "Send a payment",
  "description": "Purpose: Sends a payment order to an external system.\nCall when: A confirmed payment is ready for irreversible submission to the provider.\nRequired arguments: counterparty_id, amount_minor, purpose\nExample: fina_payment_send({\"counterparty_id\":\"cp_42\",\"amount_minor\":12500,\"purpose\":\"invoice-17\"})",
  "inputSchema": {
    "type": "object",
    "properties": {
      "counterparty_id": { "type": "string" },
      "amount_minor": { "type": "integer" },
      "purpose": { "type": "string" }
    },
    "required": ["counterparty_id", "amount_minor", "purpose"]
  },
  "outputSchema": {
    "type": "object",
    "properties": {
      "payment_id": { "type": "string" }
    }
  },
  "annotations": {
    "readOnlyHint": false,
    "destructiveHint": true,
    "idempotentHint": true,
    "openWorldHint": true
  },
  "_meta": {
    "dev.agentools/action": {
      "side_effect": "irreversible",
      "confirmation": "double_confirm",
      "idempotent_commit": true,
      "permissions_hint": ["fina.payment.send"],
      "content_origin": "untrusted_external"
    }
  }
}
```

The amount is recorded as an integer in minor units (`TLP-32`); the `amount_minor` variable is declared as
an `integer`, not a `number`, because the value is exact.

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §B7 (Descriptor pinning, anti-rug-pull) | TLP-18, TLP-19, TLP-20, TLP-21, TLP-22, TLP-23 |
| §I2 (argument origin tag) | TLP-24, TLP-25 |
| §E2 (Use of open enumerations instead of closed ones) | TLP-13, TLP-28 |
| §E5 (Schematic Hygiene) | TLP-26, TLP-27, TLP-29, TLP-33, TLP-34 |
| §E6 (no expansion points "for reserve") | TLP-6, TLP-12 |
| §J9 (wire open, authentication closed) | TLP-26, TLP-27 |
| D5 (number accuracy and interaction with JCS) | TLP-32 |
| `DR-02` §2–§3 (A and B keyword lists) | TLP-28, TLP-29, TLP-30, TLP-31 |
| `DR-02` §7 (Condition T-3) | TLP-30 |

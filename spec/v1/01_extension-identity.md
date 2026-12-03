# 01 — Extension Identity & Negotiation: Extension Identity and Declaration

> Specification revision: `v1` (composition and status — `README.md`). The basis for the wire protocol is the
> MCP revision `2026-07-28`, fixed by the pin `spec/vendor/mcp/2026-07-28/PIN.md`. Conventions, glossary, and
> conformance levels are defined in `00_overview.md`. Normative keywords are defined according to
> [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The document addresses the first question raised by the counterparty about AgenTools: **what it is, what it
is called, where it is defined, and what happens when the other party is unaware of it.** Identity is the
only place where the privacy of the package meets the procedural rules of SEP-2133, and it is the only place
where the vendor prefix is declared, from which all revision addresses are derived.

The default document level is `L1` (`00_overview.md` §4); there are no deviations from this level in the
document. The schema for the document is `schema/extension-declaration.json`.

---

## 1. Extension Category: Unofficial (as per SEP-2133)

SEP-2133 (status `Final`) introduces the Extensions Track and two categories of extensions. The
**Unofficial** category is described verbatim as "not recognized by MCP governance and may be introduced and
governed by developers outside the MCP organization," and the legal requirements of SEP-2133 (license, CLA,
section on trademarks) are addressed **only** to extensions within the Official-track of the MCP
organization.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 8 (SEP-2133, Final), status `confirmed` against pin.

**EXT-1 (MUST, L1).** The revision author MUST declare AgenTools an MCP extension in the category
`Unofficial per SEP-2133`. This rule owns that declaration. Implementation manifests, package READMEs and
wire declarations refer to it.

**EXT-2 (MUST NOT, L1).** The revision author MUST NOT infer Official-track obligations concerning
licensing, CLAs or trademarks from the `Unofficial` category and MUST NOT claim MCP governance recognition.
SEP-2133 addresses Official extensions within the MCP organization. AgenTools is outside that organization,
so a private package does not conflict with SEP-2133.

**EXT-3 (MUST, L1).** An implementation that declares the extension MUST follow its rules as it follows the
core protocol rules. The `Unofficial` category describes procedural status and leaves the declaring party's
obligations intact.

## 2. Extension Identifier and Versioning

**EXT-4 (MUST, L1).** The extension identifier is `dev.agentools/core`. Revision `v1` defines only this
identifier, including for scenarios and audit.

**EXT-5 (MUST, L1).** Under SEP-2133, a breaking change MUST use a new extension identifier, such as
`dev.agentools/core-v2`. A change is breaking if an existing conforming implementation would fail or behave
incorrectly. Removing or renaming a field, changing its type, changing existing behavior or adding a
required field are breaking changes.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 10 (SEP-2133, Final), the definition of the breaking change and the `-v2` suffix format are confirmed verbatim.

**EXT-6 (MUST NOT, L1).** The extension data key MUST NOT include a version. This excludes
`dev.agentools/action-v1`, `dev.agentools/action/v1` and every other version suffix on the key. The dated
specification revision, the declaration's `specRevision` field (§5) and the extension identifier suffix
(`EXT-5`) already carry version information. Another version could diverge from them.

**EXT-7 (MUST, L1).** The sole extension data key is `dev.agentools/action`. Its object contains the fields
for the tool profile and invocation specified in document `02`.

## 3. Grammar of `_meta` keys

The `_meta` key grammar is defined by the protocol core and is explicitly stated in the pin: the prefix is
optional, and if specified, it represents a series of labels separated by periods, followed by a `/`; a
label must start and end with a letter or digit, and may contain letters, digits, and hyphens; the name
after `/` must not be empty and must start and end with an alphanumeric character, and may contain hyphens,
underscores, and periods.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 11, source `schema.json` (`$defs.MetaObject.description`), commit `9d700ed6`, status `confirmed`.

**EXT-8 (MUST, L1).** A revision-owned `_meta` key MUST match
`^dev\.agentools/(?:[A-Za-z0-9]|[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9])$`. This restricts the protocol
grammar to a single prefix. The full protocol grammar is
`^(?:(?:[A-Za-z]|[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9])(?:\.(?:[A-Za-z]|[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9]))*/)?(?:[A-Za-z0-9]|[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9])?$`.
The revision linter checks keys across specification documents, schemas, examples and vectors.

Both forms are intentionally written without consecutive occurrences of the `]` and `(` characters: the
linter for the revision searches for Markdown links using a regular expression throughout the file, and such
a sequence within the regular expression produces a false "broken link" error. Classes of characters
separated by an alternative provide an equivalent language without this sequence.

**EXT-9 (MUST NOT, L1).** The revision author MUST NOT introduce a key with an MCP-reserved prefix. The
second prefix label cannot be `modelcontextprotocol` or `mcp`, so a key cannot match
`^[A-Za-z][A-Za-z0-9-]*\.(?:modelcontextprotocol|mcp)(?:[./])`. The second label of `dev.agentools` is
`agentools`.

**EXT-10 (MUST NOT, L1).** An implementation MUST NOT carry profile data outside the keys this document
declares. An unprefixed name in `_meta` or a key with another vendor's prefix does not carry AgenTools data,
even when its structure matches the profile.

## 4. Vendor Prefix and `$id` Schema Base

**EXT-11 (MUST, L1).** This rule defines the vendor prefix `dev.agentools` and the schema `$id` base
`https://agentools.dev/schema/v1/`. Every schema MUST derive its `$id` by appending its filename to the
base. Authoring schemas insert `authoring/` before the filename. A change of publisher changes this
declaration, from which the identifiers are derived.

The owner confirmed the selection of `agentools.dev` and retained `dev.agentools` according to decision D144
(Q-5). This decision does not change the namespace's potential for closure; it simply records the revision
identifiers, but does not constitute a statement of publication or trademark (Q-10).

**EXT-12 (MUST NOT, L1).** An implementation MUST NOT fetch a revision schema by its `$id`. That identifier
names a namespace. Every schema reference resolves offline (`00_overview.md`, `OVR-17`), so changing the
`$id` base does not change references within the revision.

## 5. Extension Announcement and Negotiation

The location of the capability is specified by a protocol pin: the `extensions` map resides within the
client's capability object, and the client's capability object is passed **in each request** within the
`_meta` section for per-request communication, under the key `io.modelcontextprotocol/clientCapabilities`.
The server's capabilities are declared in the `server/discover` response. The key of the map is the
identifier of the extension, and the value is the object containing its configuration. An empty object
indicates support without configuration.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 9, source `schema.json` (`$defs.ClientCapabilities.properties.extensions` via `$defs.RequestMetaObject`): per-request placement is confirmed by the pin schema.

**EXT-13 (MUST, L1).** A supporting party MUST advertise the extension in the `capabilities.extensions` map.
Clients include it in per-request `_meta` on every request. Servers include it in their `server/discover`
response. A party MUST NOT infer a declaration from a previous request. An absent entry means that the
current request has no declaration.

**EXT-14 (MUST, L1).** A declaring party MUST include the AgenTools revision it implements in the settings
object's `specRevision` field. A receiver that finds no `specRevision` MUST treat the declared revision as
unknown and follow `EXT-15` as it would for a peer without the extension.

**EXT-15 (MUST, L1).** When a peer omits the declaration, a supporting party MUST fall back to core behavior
or return a typed error if the requested operation requires the extension. Core behavior is the default.
Refusal is permitted only when the operation is meaningless without the extension, such as committing an
action that requires confirmation. Document `09` specifies the error class and form.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 10 (SEP-2133, Final), the graceful degradation formula is confirmed verbatim.

**EXT-16 (MUST NOT, L1).** An implementation MUST NOT reject a message solely because the extension
declaration is missing or the map contains an unknown identifier. It MUST NOT interpret any identifier other
than `dev.agentools/core` or its versioned successors as an AgenTools declaration. Apply must-ignore to
unknown entries as described in document `09`.

**EXT-17 (MUST NOT, L1).** An implementation MUST NOT apply list-result caching rules to an extension
declaration in a `server/discover` response. The pinned protocol does not attach the list-result lifetime
and cache-scope fields to that response. The declaration is valid for the exchange in which it was received.
RAG: ✅ 2026-07-27 — findings/P1-mcp-final-delta.md, page 3, source `schema.json` (`$defs.DiscoverResult.properties`: no cache expiration fields), status `changed` relative to reconnaissance; the rule basis is taken from the pin schema.

## 6. Declaration Schema and Examples

The `schema/extension-declaration.json` schema describes the **format of the map** for declared extensions:
the key is the identifier, and the value is a configuration object. The schema is published and therefore
open: it accepts unknown entries (`00_overview.md` §5, `DR-01` §J9), and the key's grammar is checked by the
`EXT-8` rule and the revision linter. The closed version resides in
`schema/authoring/extension-declaration.json` and is generated.

Example 1 – Correctly declaring an extension by the party implementing revision `v1`:

```json
// example: extension-declaration.json
{
  "dev.agentools/core": {
    "specRevision": "v1"
  }
}
```

Example 2 – Announcement with an INVALID key: `agentools/v1` violates `EXT-8` (prefix is not equal to
`dev.agentools`), is not equal to identifier `EXT-4`, and carries a versioned suffix in the name, contrary
to `EXT-6`. This key satisfies the `_meta` grammar of the protocol itself – `SHOULD` in reverse-DNS, rather
than `MUST`; it is invalid precisely according to revision standards, and this is exactly the difference for
which `EXT-8` exists. Both implementations must behave the same way: the message is accepted (open channel,
must-ignore), but the AgenTools announcement does not make this entry valid – the side behaves as if the
extension is not declared (`EXT-15`, `EXT-16`). The revision linter rejects the same key: tolerance on the
channel, strictness on the linter.

```json
// example: extension-declaration.json
{
  "agentools/v1": {
    "specRevision": "v1"
  }
}
```

## Decision coverage DR-01

| Decision | Rules |
|:--|:--|
| §A1 (MCP extension using SEP-2133, not "layer adjacent") | EXT-1, EXT-2, EXT-3, EXT-13 |
| §A2 (prefix `dev.agentools`, version not in key) | EXT-4, EXT-5, EXT-6, EXT-7, EXT-8, EXT-9, EXT-10 |
| §A3 (modern-only: announcement only in terms of PIN `2026-07-28`) | EXT-13, EXT-17 |
| §E3 (must-ignore for unknown records) | EXT-16 |
| §E5 (offline resolution of link schemes) | EXT-12 |
| §E6 (extension point only in conjunction with the consumer) | EXT-4, EXT-7 |
| D46 (single vendor prefix and `$id` base) | EXT-11, EXT-12 |
| SEP-2133: Graceful degradation and versioning with identifier | EXT-5, EXT-15 |

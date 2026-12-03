# spec/

Normative AgenTools specification. The protocol has one revision, `v1`
(`spec/v1/`); there is no predecessor and no migration ladder.

The MCP pin `2026-07-28` is a vendored external schema
(`spec/vendor/mcp/2026-07-28/`), not an AgenTools revision.

| Revision | MCP pin | Status |
| --- | --- | --- |
| `v1` | 2026-07-28 | the only revision |

A revision consists of normative documents (`NN_<slug>.md` with numbered
rules such as `EXT-1` or `ALC-T3`) and JSON Schema (`schema/*.json`, dialect
2020-12). The documents state in words what the schemas state in structure.
The platform contract is in `spec/platform/v1/`.

Integrity check: `python3 tools/spec_lint.py spec/v1`. The linter picks its
profile from the directory name; an unknown name is an error.

The normative text of `spec/v1` is currently written in Russian; see
[proposals](../docs/developer/proposals.md).

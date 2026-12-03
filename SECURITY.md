# Security policy

## Reporting a vulnerability

Please report suspected vulnerabilities privately through a GitHub Security Advisory:
<https://github.com/axiomasoft/agentools/security/advisories/new>.
Do not open public issues with exploit details.

Include:

- the affected package and commit,
- reproduction steps or a proof of concept,
- the impact (confidentiality, integrity, availability).

There is no bug bounty and no guaranteed response time.

## Scope

Security fixes target the current `main` branch of:

| Component | Package |
| --- | --- |
| PHP SDK | `agentools/sdk` |
| PHP platform | `agentools/platform-*` |
| Dart SDK | `agentools` |
| Dart MCP transport | `agentools_mcp_dart` |

Defects in confirmation tokens, idempotency leases, replay protection and the
event store are triaged against the guarantees in
`verification/root/contracts/`. A fix may require key rotation; see
[operations](docs/user/operations.md).

Upstream MCP certification is not claimed and is out of scope.

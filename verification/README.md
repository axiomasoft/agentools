# Verification contracts and receipts

- `root/contracts/` holds the versioned contracts the release-evidence gates
  enforce (confirmation security, token replay, idempotency lease, event
  store, supply chain, compatibility, resource envelopes and others).
- `artifacts/` holds the machine-readable receipts those gates write. A
  receipt describes the commit and host it was produced on; regenerate it
  before relying on a verdict.
- `findings/` is a gitignored local output directory.
- `provenance.json` records the byte digests of the contracts when they were
  extracted into this directory; `decisions/` holds the one recorded decision
  a gate still reads.

How the gates run is described in
[docs/developer/release-evidence.md](../docs/developer/release-evidence.md).

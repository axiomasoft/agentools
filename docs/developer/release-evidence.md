# Release evidence

Beyond routine CI, two workflows produce digest-qualified evidence that a
specific commit is fit to become a private release candidate. Neither
publishes anything: evidence never authorizes publication on its own.

```mermaid
flowchart TD
    subgraph extended["extended.yml (weekly, manual)"]
        e1["ci_gate.py --all + semantic parity"] --> e2["adversarial corpus"]
        e2 --> e3["mutation gate"]
        e3 --> e4["storage chaos (PostgreSQL schedules)"]
        e4 --> e5["resource envelopes"]
    end
    subgraph rc["private-rc.yml (manual on main)"]
        r1["supply-chain policy"] --> r2["all conformance layers, package gate,<br/>adversarial, mutation, chaos, resources"]
        r2 --> r3["release-candidate subjects<br/>(reproducible archives)"]
        r3 --> r4["SBOM and provenance"]
        r4 --> r5["aggregate RC receipt"]
        r5 --> r6["hardening evidence, acceptance matrix,<br/>docs gate, consumer drills"]
        r6 --> r7{{"validate --require-private-ready"}}
    end
```

| Step | Tool | Output |
| --- | --- | --- |
| Package archives and clean consumers | `tools/package_gate.py run` | package inventory receipt |
| Adversarial corpus | `tools/adversarial_corpus.py run` | corpus receipt |
| Semantic mutants | `tools/mutation_gate.py run` | mutation receipt |
| Multi-process PostgreSQL schedules | `tools/storage_chaos.py run` | chaos receipt |
| Resource envelopes | `tools/resource_gate.py run` | resource receipt (timing bound to host fingerprint) |
| Reproducible RC subjects | `tools/release_candidate.py run` | RC subjects and reproducibility receipt |
| SBOM and provenance | `tools/sbom_gate.py run` | SPDX documents (gitignored) and provenance receipt |
| RC aggregate | `tools/private_rc_gate.py run` | aggregate RC receipt |
| Hardening execution | `tools/hardening_evidence.py` | `verification/findings/` (gitignored) |
| Acceptance matrix | `tools/release_acceptance.py capture` / `validate` | acceptance receipt |
| Documentation truth | `tools/docs_gate.py run` | docs receipt |
| Consumer and recovery drills | `tools/release_consumer_gate.py capture` | consumer receipt |
| Release decision packet | `tools/private_release_gate.py capture` / `validate` | decision packet |

Contracts for these gates are in `verification/root/contracts/`; receipts are
written to the ignored `verification/artifacts/` directory. Run `conformance/bin/integrated-gate` to create the conformance reports under `out/evidence/conformance/`.

Automation consuming phase-prefixed receipts must regenerate them for its candidate and use the descriptive filenames, including `package-gate.json`, `private-rc.json` and `acceptance-matrix.json`. Platform receipts now identify the subsystem in `owner`. A receipt describes the commit and host
it was produced on; copying it to another commit does not make it current.

To reproduce locally you need every dependency (`bash scripts/ci-bootstrap.sh`),
an isolated PostgreSQL test database (see [Testing and CI](testing.md)) and a
committed checkout. Run the steps above in table order.

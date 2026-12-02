# Proposals

Larger changes that were identified but deliberately not made in a cleanup
pass, because each one needs its own design decision or touches normative
or release-evidence inputs.

## Translate the normative specification and fixtures to English

`spec/v1/*.md` and the `title`/`description` fields of many `fixtures/v1`
vectors are written in Russian, as are messages of `tools/spec_lint.py`,
`tools/close_schema.py`, `tools/rules_index.py` and `tools/ci_gate.py`.
The spec documents are pinned by `spec/v1/revision.lock.json` and the
semantic manifest, so translation must be done as one reviewed change that
regenerates the lock, the rule index and the coverage report together.

## Rename release-evidence artifacts away from plan phase numbers

Receipts in `verification/artifacts/` (`P1-…`, `P7-…`, `P8-…`, `P9-…`,
`P10-…`), `verification/decisions/D13.json`, suite owners in
`tools/platform_gate.py` (`P2.1` … `P13.3`) and docstrings of the gate tools
still use planning phase numbers. They are wired into gate code, receipts and
digests. Proposal: introduce descriptive names (for example
`package-gate.json`, `private-rc.json`, `acceptance-matrix.json`), map them in
one module, regenerate all receipts in a single private-RC run, and drop the
phase numbers from code and messages.

## Move platform contract data out of `docs/platform`

`docs/platform/*.json`, `downstream-contracts.zip` and the Python helpers in
that directory are inputs of `tools/platform_gate.py` and the package
consumer tests, not documentation. Move them to `spec/platform/v1/contract/`
(or similar) and keep only prose in `docs/`.

## Check composite actions in the workflow policy

`tools/ci_policy.py check-workflows` inspects `.github/workflows/*.yml` only.
The new `.github/actions/setup/action.yml` pins its actions by SHA, but the
policy does not verify them against `.ci/supply-chain-lock.json` yet. Extend
the policy to walk local composite actions referenced with `uses: ./…`.

## Avoid running SDK tests twice in CI

`tools/ci_gate.py --layer 3` runs every SDK `test_command` from
`conformance/sdks.json` (PHPUnit and `dart test`), which the `php-sdk` and
`dart-sdk` CI jobs already run. Either let layer 3 accept an option to skip
registered SDK tests when the caller has run them, or drop the SDK test
commands from the registry and keep only adapter commands.

## Pay down the PHPStan baselines of the platform packages

`packages/agentools-model-adapter` (63 findings) and
`packages/agentools-postgres` (89 findings) carry `phpstan-baseline.neon`
files. All findings are in tests (mixed array shapes, nullable access,
always-true assertions). Fix them and delete the baselines.

## Speed up the tree-scan gate test

`tools/tests/test_platform_gate.py::GateTests::test_boundary_current_tree`
takes about seven minutes because it tokenises every PHP file in the
repository through a PHP subprocess. Cache token streams per file digest or
tokenise in one PHP process to bring the `tools` CI job under two minutes.

## Format the Dart sources and enforce it

`dart format --set-exit-if-changed` reports five unformatted files in
`dart/agentools`. Format them and add the check to the `lint (dart)` job.

## Decide the repository visibility and license wording

The GitHub repository is public while `LICENSE` calls the code confidential
and the docs gate requires the word "proprietary". Decide whether the source
stays public under a proprietary license or the repository becomes private,
and align `LICENSE`, `README.md` and `tools/docs_gate.py`.

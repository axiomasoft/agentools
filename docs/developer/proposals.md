# Proposals

These changes need a coordinated update to a published contract, a verification
gate, or an owner decision.

## Translate the normative specification and fixtures to English

`spec/v1/*.md` and the `title`/`description` fields of many `fixtures/v1`
vectors are written in Russian, as are messages of `tools/spec_lint.py`,
`tools/close_schema.py`, `tools/rules_index.py` and `tools/ci_gate.py`.
The spec documents are pinned by `spec/v1/revision.lock.json` and the
semantic manifest, so translation must be done as one reviewed change that
regenerates the lock, the rule index and the coverage report together.

## Rename release-evidence artifacts away from plan phase numbers

Release receipts, suite owner identifiers and gate messages use historical
phase numbers. Introduce descriptive names for the package gate, private
release candidate and acceptance matrix in a coordinated migration. Update
readers and regenerate the receipts together so their digests remain valid.

## Move platform contract data out of `docs/platform`

`docs/platform/*.json`, `downstream-contracts.zip` and the Python helpers in
that directory are inputs of `tools/platform_gate.py` and the package
consumer tests, not documentation. Move them to `spec/platform/v1/contract/`
(or similar) and keep only prose in `docs/`.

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

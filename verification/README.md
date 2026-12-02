# Verification inputs and evidence

This directory owns executable verification contracts independently of planning tools.
`root/contracts/` contains the versioned gate contracts; `provenance.json` records their extraction from the migrated plan documents. That extraction was byte-checked against the recorded SHA-256. `decisions/` carries the relevant decision in its migrated JSON format.

`findings/` is a local gitignored directory for reports produced by owner commands. It is not committed source and is not current execution evidence until regenerated. `artifacts/` contains corresponding machine-readable receipts; regenerate them with the commands in DEVELOPMENT.md before relying on a current verdict. Copied receipts are never relabelled as fresh execution.

The original plans and their JSON migration remain independent historical/project records. Gate changes belong here and in their owning tools, not in those plans.

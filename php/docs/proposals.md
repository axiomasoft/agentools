# PHP SDK: proposed changes

Changes found while reviewing `php/` that are larger than a local fix: they change a
public contract, need a decision at the specification level, or touch another package.
Each entry names the current behaviour, the risk and the proposed direction.

## Security

### Default-allow in the reference `RegistryToolPort`

An empty `permissions_hint` allows the call. The specification makes the hint advisory
(TLP-16), so this is spec-conformant, but the reference adapter is what integrators copy.
Proposal: make the reference adapter deny by default and document how to opt in.

## Structure

### Several reference types per file

`reference/Confirmation/SliceConfirmationDependencies.php` declares nine classes and two
other reference files declare two each. They load only because the file is included for
the main class. Production code (`src/`) is now one type per file and a test enforces it;
the same rule could be applied to `reference/` once its consumers are adjusted.

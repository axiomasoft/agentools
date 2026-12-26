# Conformance runner

`conformance/bin/run` executes the `behavior` vectors of protocol revision
`v1` against a separate adapter process. The dialogue is defined in
`spec/v1/11_conformance-harness.md` (harness protocol `1.1`):
`start → config → run × N → stop`. The runner owns fixtures and expectations;
the adapter implements behaviour and writes only protocol JSON lines to
stdout.

```mermaid
sequenceDiagram
    participant R as conformance/bin/run
    participant A as adapter process
    R->>A: start
    R->>A: config
    loop each vector
        R->>A: run (spec_rev, spec_rule_ids, conformance_level, given, script)
        A->>R: probe_call
        R->>A: probe_result
        A->>R: result
    end
    R->>A: stop
```

## Run it

```sh
composer install --working-dir=conformance
php conformance/bin/run \
  --adapter 'php conformance/tests/fixtures/adapters/probe.php' \
  --vectors conformance/tests/fixtures/probe-corpus \
  --spec-rev v1 \
  --report out/conformance-report.json
```

`--rules` selects a slice by `spec_rule_ids`: exact identifiers and `PREFIX-*`
patterns, comma-separated. The normalised selection is written to the report;
an invalid selector or one that matches nothing fails the run.

The adapter never receives `expect`, `id`, `title` or `vector_class`. Boundary
calls travel as `probe_call` / `probe_result` pairs; the runner builds
`tool_calls` and `observations` from that transcript and rejects them if an
adapter puts them in its final `result`.

| Exit code | Meaning |
| --- | --- |
| `0` | every check passed |
| `1` | the system under test failed, including timeouts and adapter exits |
| `2` | protocol or runner error |
| `3` | invalid command line |

When an adapter closes its input early, times out, or exits unsuccessfully,
the runner records the reason in the optional top-level `adapter_error` field
and exits with code 1. Completed vectors keep their individual results. On
Linux with `setsid` and PHP's POSIX extension, cleanup also terminates helpers
in the adapter's process group. Other environments terminate the direct adapter.

Report statuses are a closed set: `pass`, `fail`, `warn`, `not-testable`,
`baseline-expected`. There is no `skip`. Failure severity comes from
`rules.json`; `not-testable` is allowed only with the rule's verbatim reason.

## Baseline

`conformance/baseline/reference.json` maps `<vector-id>` or
`<vector-id>:<check-id>` to an accepted deviation with `reason`, `owner`,
`since` and `issue`. It is intentionally empty: the reference adapter must
stay green without exceptions, and a baseline entry whose deviation has
disappeared is an error.

## Adapters

| Adapter | Command |
| --- | --- |
| Reference | `php conformance/adapters/reference/adapter.php` |
| PHP SDK | `php php/conformance/adapter.php` |
| Rust SDK | `bash -c 'cd rust && cargo run --quiet -p agentools-conformance'` |
| Dart SDK | `dart run dart/agentools/conformance/adapter.dart` |

SDK adapters are registered in `conformance/sdks.json`. The reference adapter
is not a source of semantics; the frozen revision and vector corpus are.

## Gates

`python3 tools/ci_gate.py --all` runs the four conformance layers in order:

1. spec lint and fixture structure,
2. freshness of derived artifacts (rule index, closed schemas, coverage),
3. runner tests and each registered SDK's test command,
4. revision lockstep, harness self-test and the integrated reference gate.

`conformance/bin/lockstep` first checks that the `spec/v1` corpus matches the
annotated tag `spec-v1` or, while that tag does not exist, that
`spec/v1/revision.lock.json` is current; then that every registered SDK declares the same
revision (`extra.agentools.spec_rev` in `php/composer.json`,
`package.metadata.agentools.spec_rev` in `rust/crates/agentools-conformance/Cargo.toml`,
`agentools.spec_rev` in `dart/agentools/pubspec.yaml`).

`conformance/bin/semantic-parity` checks that reference, PHP and Dart
reports cover the same case set with zero failures.

## MCP scenarios

`conformance/mcp/bin/run` runs the pinned official MCP conformance package
(`conformance/mcp/package-lock.json`) against the Dart MCP transport and
writes `out/evidence/conformance/mcp-official/`. Install it with
`npm ci --ignore-scripts --prefix conformance/mcp`.

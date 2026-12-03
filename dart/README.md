# Dart packages

| Package | Path | Role |
| --- | --- | --- |
| `agentools` | `agentools/` | Dart SDK for protocol revision v1, plus the `agentools_testkit.dart` test library |
| `agentools_mcp_dart` | `agentools_mcp_dart/` | MCP transport for the SDK; depends on `agentools` by path |

Both packages use `publish_to: none` and are tested on Dart 3.13.7.

```bash
cd agentools && dart pub get && dart analyze --fatal-infos && dart test
cd ../agentools_mcp_dart && dart pub get && dart analyze --fatal-infos && dart test
```

See the [Dart SDK guide](../docs/user/guides/dart-sdk.md) for usage and the
[design proposals](docs/proposals.md) for open contract decisions.

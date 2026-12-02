# agentools (Dart)

Dart implementation of AgenTools protocol revision **v1**.

```dart
import 'package:agentools/agentools.dart';
```

Import only `package:agentools/agentools.dart`, never `lib/src`. Test doubles
are in `package:agentools/agentools_testkit.dart` and must not be used in
production code.

## Develop

```bash
dart pub get
dart analyze --fatal-infos
dart test
```

Some parity tests call the PHP SDK as an oracle, so run
`composer install --working-dir=php` first.

## Documentation

- [API.md](API.md)
- [Dart SDK guide](../../docs/user/guides/dart-sdk.md)

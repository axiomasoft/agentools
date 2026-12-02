import 'package:agentools/agentools.dart';

void main() {
  const marker = PackageSmokeMarker();
  if (marker.revision() != 'v1') {
    throw StateError('unexpected smoke revision');
  }
}

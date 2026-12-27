import 'package:test/test.dart';

import 'write_recovery_worker.dart';

void main() {
  for (final item in recoveryCases()) {
    test('recovery.${item['id']}', () async {
      expect(await exerciseRecovery(item), item['expected']);
    });
  }
}

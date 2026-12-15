import 'package:familyshield_parent/features/children/internet_state.dart';
import 'package:familyshield_parent/providers/controls_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Mutant: counting rows instead of matching the current roster lets a removed
  // device block confirmation, or a new device inherit an old confirmation.
  for (final action in ['pause', 'resume']) {
    for (final row in [
      ('removed', ['a'], [('a', '1', 'acked'), ('b', '2', 'unknown')], InternetState.confirmed),
      ('new', ['a', 'c'], [('a', '1', 'acked')], InternetState.partial),
      ('missing command', ['a'], [('a', null, 'acked')], InternetState.partial),
      ('duplicate', ['a'], [('a', '1', 'acked'), ('a', '1', 'acked')], InternetState.partial),
      ('complete', ['a', 'b'], [('a', '1', 'acked'), ('b', '2', 'acked')], InternetState.confirmed),
      ('empty', <String>[], [('a', '1', 'acked')], InternetState.partial),
    ]) {
      test('$action receipt with ${row.$1} membership', () {
        final status = ChildInternetStatus.fromResponse({
          'internetRequest': {
            'action': action,
            'devices': [
              for (final receipt in row.$3)
                {'deviceId': receipt.$1, 'commandId': receipt.$2, 'status': receipt.$3},
            ],
          },
        }).forDevices(row.$2);
        expect(status.state, row.$4);
        expect(status.deviceStatuses, hasLength(row.$2.length));
      });
    }
    test('$action keeps a missing command distinct from an unavailable receipt', () {
      final status = ChildInternetStatus.fromResponse({
        'internetRequest': {
          'action': action,
          'devices': [
            {'deviceId': 'new', 'commandId': null, 'status': 'unknown'},
            {'deviceId': 'waiting', 'commandId': '2', 'status': 'unknown'},
          ],
        },
      }).forDevices(['new', 'waiting', 'missing']);
      expect(status.excludedDevices, {'new'});
      expect(status.state, InternetState.partial);
    });
  }
}

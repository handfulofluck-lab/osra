import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';

/// #1349 / A6: the diagnostic log must be compile-time opt-in, never a default-on print.
///
/// A build with no `--dart-define=ALERTS_BULK_LOG=true` compiles `kAlertsBulkLog` to false, so the
/// branch in `_logState` is dead code and no map is printed from a released app.
void main() {
  test('the bulk-state log is off unless the define is passed', () {
    expect(kAlertsBulkLog, isFalse,
        reason: 'the default must be false; only a test build opts in');
  });

  test('the state serialises ids and attemptCounts only', () {
    final state = AlertsBulkState(
      readVersions: const {'a1': 2},
      dismissedVersions: const {'a2': 1},
    );
    expect(state.toJson(), {
      'r': {'a1': 2},
      'd': {'a2': 1},
    });
  });
}

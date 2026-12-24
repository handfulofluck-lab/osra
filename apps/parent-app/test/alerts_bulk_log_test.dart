import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';

/// #1349 / A6: the diagnostic log must be compile-time opt-in, never a default-on print, and it
/// must survive the two things Codex found in the first readback:
///  1. its output was never asserted, so removing the early return kept every test green;
///  2. logging after `await _persist` read `state` on a disposed notifier and threw.
void main() {
  Alert alert(String id, {int attemptCount = 1, String title = 'Private title'}) =>
      Alert(
        id: id,
        childId: 'child-1',
        severity: 'warning',
        category: 'app_blocked',
        title: title,
        body: 'Private body',
        attemptCount: attemptCount,
      );

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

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

  test('the diagnostic line names the action, the counts and the payload', () {
    final state = AlertsBulkState(
      readVersions: const {'a1': 2},
      dismissedVersions: const {'a2': 1},
    );
    expect(
      bulkLogLine('markRead', state),
      'OSRA-BULK markRead read=1 dismissed=1 {"r":{"a1":2},"d":{"a2":1}}',
    );
  });

  test('a default build prints nothing for a bulk action', () async {
    final lines = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) lines.add(message);
    };
    try {
      // No `logEnabled`: this is the compiled-in default, and CI compiles without the define.
      final notifier = AlertsBulkNotifier();
      await notifier.markRead([alert('a1')]);
      expect(lines, isEmpty,
          reason: 'a released build must not print read/dismissed maps');
    } finally {
      debugPrint = original;
    }
  });

  test('an opted-in build prints one line with the action and the payload, no title', () async {
    final lines = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) lines.add(message);
    };
    try {
      final notifier = AlertsBulkNotifier(logEnabled: true);
      await notifier.markRead([alert('a1', attemptCount: 3)]);
      expect(lines, hasLength(1));
      expect(lines.single, startsWith('OSRA-BULK markRead read=1 dismissed=0 '));
      expect(lines.single, contains('"r":{"a1":3}'));
      // The line carries ids and numbers only — never a title, body or name.
      expect(lines.single, isNot(contains('Private title')));
      expect(lines.single, isNot(contains('Private body')));
    } finally {
      debugPrint = original;
    }
  });

  test('disposing while the write is in flight neither throws nor logs again', () async {
    final lines = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) lines.add(message);
    };
    try {
      final notifier = AlertsBulkNotifier(logEnabled: true);
      // Mutant: log after `await _persist` and this throws
      // "Bad state: Tried to use AlertsBulkNotifier after dispose was called".
      final pending = notifier.markRead([alert('a1')]);
      notifier.dispose();
      await pending;
      // The one line is the snapshot taken before the write; disposal suppresses anything after it.
      expect(lines, hasLength(1));
      expect(lines.single, startsWith('OSRA-BULK markRead read=1'));
    } finally {
      debugPrint = original;
    }
  });
}

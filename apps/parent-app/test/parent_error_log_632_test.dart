import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:familyshield_parent/api/permission_errors.dart';

/// osra#632 and osra#633, row 3: a build from a store writes nothing about an error to the phone's log.
void main() {
  List<String?> logged(void Function() run) {
    final lines = <String?>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => lines.add(message);
    try {
      run();
    } finally {
      debugPrint = original;
    }
    return lines;
  }

  // Mutant: the write without its condition.
  test('an error is written in a debug build and in no other', () {
    const error = FormatException('Unexpected character', '{"name":"made up"');
    expect(logged(() => logParentError(error)), hasLength(1), reason: 'tests run in a debug build');
    expect(logged(() => logParentError(error, debugBuild: false)), isEmpty);
  });

  // Mutants: another default, a caller that decides for itself, a new place that writes to the log.
  test('no place in the app decides for itself or writes past the condition', () {
    final sources = {
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart')) file.path.replaceAll(r'\', '/'): file.readAsStringSync(),
    };
    expect(sources['lib/api/permission_errors.dart'],
        contains('void logParentError(Object error, {bool debugBuild = kDebugMode}) {'));
    expect(sources.values.where((s) => s.contains('debugBuild:')), isEmpty);
    final writes = RegExp(r'\b(debugPrint|debugPrintStack|print|stdout\.write(ln)?|(developer|dev)\.log)\(');
    expect(
      {for (final entry in sources.entries) if (writes.hasMatch(entry.value)) entry.key: writes.allMatches(entry.value).length},
      {
        'lib/api/permission_errors.dart': 1,
        // Counts and states of a bulk action, no content: alerts_bulk_log_test.dart.
        'lib/providers/alerts_bulk_provider.dart': 1,
      },
    );
  });
}

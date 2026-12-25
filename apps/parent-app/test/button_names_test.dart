import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A button that shows only a picture needs a name, or a screen reader says just "button".
///
/// Breaks when any `tooltip:` is taken off an icon button in `lib`.
void main() {
  /// Still without a name, on a page that is being rebuilt. This list may only get shorter.
  const known = {'lib/features/rules/rules_editor_screen.dart: Icons.delete_outline'};

  test('every icon button has a name', () {
    final unnamed = <String>{};
    var buttons = 0;
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final start in RegExp(r'\bIconButton(\.\w+)?\(').allMatches(source)) {
        buttons++;
        var open = 1;
        var end = start.end;
        for (; open > 0 && end < source.length; end++) {
          if (source[end] == '(') open++;
          if (source[end] == ')') open--;
        }
        final button = source.substring(start.start, end);
        if (button.contains('tooltip:')) continue;
        final icon = RegExp(r'Icons\.\w+').firstMatch(button)?.group(0) ?? 'no icon';
        unnamed.add('${file.path.replaceAll(r'\', '/')}: $icon');
      }
    }
    expect(buttons, greaterThan(20), reason: 'the search itself has to find the buttons');
    expect(unnamed, known);
  });

  test('everything else that can be tapped says that it is a button', () {
    // Breaks when the `Semantics(button: …)` around an InkWell or GestureDetector is taken off.
    final silent = <String>{};
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final start in RegExp(r'\b(InkWell|GestureDetector)\(').allMatches(source)) {
        final before = source.substring(start.start < 700 ? 0 : start.start - 700, start.start);
        if (!RegExp(r'Semantics\([^;]*$').hasMatch(before)) silent.add(file.path.replaceAll(r'\', '/'));
      }
    }
    // Pages other pull requests are changing. This list may only get shorter.
    expect(silent, {
      'lib/features/alerts/alert_detail_p15.dart',
      'lib/features/alerts/alerts_p14_screen.dart',
      'lib/features/children/child_detail_screen.dart',
      'lib/features/dashboard/dashboard_screen.dart',
      'lib/features/dashboard/home_p07_screen.dart',
      'lib/features/reports/insights_v2_view.dart',
      'lib/features/settings/digest_prefs_screen.dart',
    });
  });
}

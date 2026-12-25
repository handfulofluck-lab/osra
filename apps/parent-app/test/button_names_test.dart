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
}

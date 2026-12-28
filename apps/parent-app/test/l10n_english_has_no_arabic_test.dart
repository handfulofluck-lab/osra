import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Karim, 28 Nov 2026: English screens must not show the Arabic brand word
/// «أسرة». English uses "OSRA". Mutant this catches: putting «أسرة» back into
/// any English string (for example `appTagline`).
void main() {
  test('English strings carry no Arabic letters, except the language name', () {
    final arb = jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync()) as Map<String, dynamic>;
    // The language picker shows each language in its own script.
    const allowed = {'arabic'};
    final arabic = RegExp('[؀-ۿ]');
    final offenders = <String>[
      for (final e in arb.entries)
        if (!e.key.startsWith('@') && !allowed.contains(e.key) && e.value is String && arabic.hasMatch(e.value as String))
          '${e.key}: ${e.value}',
    ];
    expect(offenders, isEmpty);
  });
}

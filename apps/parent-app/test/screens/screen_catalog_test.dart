import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screen_catalog.dart';
import 'screen_pictures.dart';

/// Quick rows about the names in the list. Whether the list is complete is checked in `pictures/complete.dart`.
void main() {
  test('picture names are different and safe as file names', () {
    final names = [for (final c in screenCatalog) c.id];
    expect(names.toSet().length, names.length);
    expect(names.where((n) => !RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(n)), isEmpty);
  });

  // Mutant: compare known faults by the raw text; then they all look new the next day.
  test('a date or a number does not change what a fault is called', () async {
    await configureDateFormatting();
    expect(stableText('Latest: Lock · Dec 24, 2026 08:41', 'en'), stableText('Latest: Lock · May 3, 2027 19:05', 'en'));
    expect(stableText('Dernière\u00a0: 24 déc. 2026', 'fr'), stableText('Dernière\u00a0: 3 mai 2027', 'fr'));
    expect(stableText('\u2068Maya\u2069 may call', 'en'), 'Maya may call');
    expect(stableText('Marching band', 'en'), 'Marching band');
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import '../test_app.dart';
import 'screen_catalog.dart';
import 'screen_harness.dart';

/// Pictures of every screen in one language, light and dark, in both sizes, plus the texts that are cut off.
///
/// The files in `pictures/` call this, one per language, so `flutter test` runs them side by side. None of them
/// is a `_test.dart` file on purpose: `flutter test` alone must stay quick. `tool/screen_pictures.sh` runs them,
/// and `tool/screen_report.dart` decides pass or fail from what they wrote.
void screenPictures(String language) {
  final out = Platform.environment['OSRA_SCREENS_DIR'] ?? 'build/screen-pictures';
  final only = RegExp(Platform.environment['OSRA_SCREENS_ONLY'] ?? '.');
  final report = <Map<String, Object>>[];

  installNoopLocalNotifications();
  setUpAll(loadGalleryFonts);

  for (final screenCase in screenCatalog.where((c) => only.hasMatch(c.id))) {
    for (final size in ScreenSize.all) {
      testWidgets('$language ${screenCase.id} ${size.name}', (tester) async {
        final result = await runScreenCase(tester, screenCase, language: language, size: size, pictureDir: out);
        report.add({
          'screen': screenCase.id,
          'language': language,
          'size': size.name,
          'pictures': result.pictures,
          'shown': [...result.shown],
          'broken': [...result.broken],
          'cut': [
            for (final f in result.faults.values) {'kind': f.kind.name, 'text': stableText(f.text, language), 'detail': f.detail},
          ],
        });
      });
    }
  }

  tearDownAll(() {
    File('$out/$language/report.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));
  });
}

/// The same words tomorrow: numbers, month names and day names become `#`, invisible direction marks go away.
/// Known faults are compared by this text, so a date in it must not make an old fault look new.
String stableText(String text, String language) {
  final symbols = DateFormat.yMd(language).dateSymbols;
  final names = {
    ...symbols.MONTHS, ...symbols.STANDALONEMONTHS, ...symbols.SHORTMONTHS, ...symbols.STANDALONESHORTMONTHS, //
    ...symbols.WEEKDAYS, ...symbols.STANDALONEWEEKDAYS, ...symbols.SHORTWEEKDAYS, ...symbols.STANDALONESHORTWEEKDAYS,
  }.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final date = RegExp('(?<![\\p{L}])(${names.map(RegExp.escape).join('|')})(?![\\p{L}])', unicode: true);
  return text
      .replaceAll(RegExp('[\u200B-\u200F\u2028-\u202E\u2066-\u2069]'), '')
      .replaceAll(date, '#')
      .replaceAll(RegExp(r'\d+'), '#')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

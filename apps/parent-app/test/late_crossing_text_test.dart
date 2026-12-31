import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/late_crossing_text.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// #2325: an arrival that the phone could report only later says when it happened.
void main() {
  final now = DateTime(2026, 12, 28, 16);
  const body = 'Your child entered School.';

  Alert alert({Object? crossedAt, String category = 'geofence', String key = 'alertBodyGeofenceEnter', String server = 'server text'}) =>
      Alert.fromJson({
        'id': 'a1', 'childId': 'c1', 'severity': 'info', 'category': category, 'title': 't', 'body': server,
        'createdAt': now.toUtc().toIso8601String(),
        'metadata': {'bodyKey': key, 'bodyParams': {'label': 'School'}, if (crossedAt != null) 'crossedAt': crossedAt},
      });

  Future<String> shown(WidgetTester tester, Alert alert, {String locale = 'en', bool hours24 = true, String text = body}) async {
    late String result;
    await tester.pumpWidget(MaterialApp(
      key: UniqueKey(),
      locale: Locale(locale),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: hours24),
            child: Builder(builder: (context) {
              result = withCrossingTime(context, alert, text, now: now);
              return const SizedBox();
            }),
          )),
    ));
    await tester.pumpAndSettle();
    return result;
  }

  String iso(DateTime at) => at.toUtc().toIso8601String();
  final today = iso(DateTime(2026, 12, 28, 14, 5));

  testWidgets('says the time today and the date on any other day, in the phone\'s clock', (tester) async {
    // Mutants: leave out the date for yesterday, or show the time in UTC.
    expect(await shown(tester, alert(crossedAt: today)), '$body This was at ${firstStrongIsolate('14:05')}.');
    expect(await shown(tester, alert(crossedAt: today), hours24: false), '$body This was at ${firstStrongIsolate('2:05\u00A0PM')}.');
    expect(await shown(tester, alert(crossedAt: iso(DateTime(2026, 12, 27, 23, 50)))),
        '$body This was on 27 Dec at ${firstStrongIsolate('23:50')}.');
    expect(await shown(tester, alert(crossedAt: iso(DateTime(2025, 12, 28, 14, 5)))),
        '$body This was on 28 Dec 2025 at ${firstStrongIsolate('14:05')}.');
    expect(await shown(tester, alert(crossedAt: today, key: 'alertBodyGeofenceExit')), contains('This was at'));
  });

  testWidgets('every language has both sentences, with Western digits', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      final code = locale.languageCode;
      for (final at in [today, iso(DateTime(2026, 12, 20, 14, 5))]) {
        final text = await shown(tester, alert(crossedAt: at), locale: code);
        expect(text, matches(RegExp('14[:.]05')), reason: code); // Indonesian writes 14.05.
        expect(text.length, greaterThan(body.length + 8), reason: code);
        expect(text, isNot(matches(RegExp('[٠-٩۰-۹]'))), reason: code);
        if (code != 'en') expect(text, isNot(contains('This was')), reason: code);
      }
    }
  });

  testWidgets('adds nothing without a time it can read, to other alerts, or to the server\'s own sentence', (tester) async {
    for (final other in [alert(), alert(crossedAt: ''), alert(crossedAt: 'soon'), alert(crossedAt: 7),
        alert(crossedAt: today, category: 'sos'), alert(crossedAt: today, key: 'alertBodyDeviceSilent'), alert(crossedAt: today, server: body)]) {
      expect(await shown(tester, other), body);
    }
    expect(await shown(tester, alert(crossedAt: today), text: ''), '');
  });
}

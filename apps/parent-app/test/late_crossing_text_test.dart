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

  // #2687 follow-up: delayed help-service and new-app alerts reuse the same localized event-time sentences.
  // Mutants:
  // - Drop `helpline_visit` or `install_request` from `_lateEventTime` -> fails localized sentence assertions.
  // - Read `crossedAt` instead of `happenedAt` for those categories -> fails `happenedAt` assertions.
  // - Allow spoofed `happenedAt` on `sos` or `tamper` -> fails category isolation assertion.
  Alert delayedAlert({
    required String category,
    required String key,
    Object? happenedAt,
    String server = 'server text',
  }) =>
      Alert.fromJson({
        'id': 'a-late',
        'childId': 'c1',
        'severity': category == 'helpline_visit' ? 'warning' : 'info',
        'category': category,
        'title': 't',
        'body': server,
        'createdAt': now.toUtc().toIso8601String(),
        'metadata': {
          'bodyKey': key,
          if (happenedAt != null) 'happenedAt': happenedAt,
        },
      });

  testWidgets('delayed helpline_visit and install_request show event time today and on earlier days', (tester) async {
    final yesterday = iso(DateTime(2026, 12, 27, 21, 15));
    for (final (cat, key) in const [
      ('helpline_visit', 'alertBodyHelplineVisit'),
      ('helpline_visit', 'alertBodyHelplineVisitNoName'),
      ('install_request', 'alertBodyAppInstalled'),
      ('install_request', 'alertBodyInstallNoName'),
    ]) {
      expect(
        await shown(tester, delayedAlert(category: cat, key: key, happenedAt: today)),
        '$body This was at ${firstStrongIsolate('14:05')}.',
        reason: '$cat/$key today',
      );
      expect(
        await shown(tester, delayedAlert(category: cat, key: key, happenedAt: yesterday)),
        '$body This was on 27 Dec at ${firstStrongIsolate('21:15')}.',
        reason: '$cat/$key yesterday',
      );
      // Without happenedAt (on time or restarted while offline): body stays unchanged.
      expect(
        await shown(tester, delayedAlert(category: cat, key: key)),
        body,
        reason: '$cat/$key on time',
      );
    }
    // Spoofed happenedAt on another category is ignored.
    expect(
      await shown(tester, delayedAlert(category: 'sos', key: 'alertBodySos', happenedAt: today)),
      body,
    );
    expect(
      await shown(tester, delayedAlert(category: 'tamper', key: 'alertBodyTamper', happenedAt: today)),
      body,
    );
  });

  testWidgets('delayed helpline_visit and install_request render localized event time in all 7 locales', (tester) async {
    final earlier = iso(DateTime(2026, 12, 20, 14, 5));
    for (final locale in AppLocalizations.supportedLocales) {
      final code = locale.languageCode;
      for (final (cat, key) in const [
        ('helpline_visit', 'alertBodyHelplineVisitNoName'),
        ('install_request', 'alertBodyAppInstalled'),
      ]) {
        final text = await shown(
          tester,
          delayedAlert(category: cat, key: key, happenedAt: earlier),
          locale: code,
        );
        expect(text, matches(RegExp('14[:.]05')), reason: '$code/$cat');
        expect(text, isNot(matches(RegExp('[٠-٩۰-۹]'))), reason: '$code/$cat');
        if (code != 'en') expect(text, isNot(contains('This was')), reason: '$code/$cat');
      }
    }
  });

  testWidgets('lateEventSentence returns standalone sentence for Child Alerts tile and null when on time', (tester) async {
    String? sentence;
    Future<String?> run(Alert a) async {
      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
              child: Builder(builder: (context) {
                sentence = lateEventSentence(context, a, now: now);
                return const SizedBox();
              }),
            )),
      ));
      await tester.pumpAndSettle();
      return sentence;
    }

    expect(
      await run(delayedAlert(category: 'helpline_visit', key: 'alertBodyHelplineVisit', happenedAt: today)),
      'This was at ${firstStrongIsolate('14:05')}.',
    );
    expect(
      await run(delayedAlert(category: 'install_request', key: 'alertBodyAppInstalled', happenedAt: iso(DateTime(2026, 12, 27, 9, 30)))),
      'This was on 27 Dec at ${firstStrongIsolate('09:30')}.',
    );
    expect(
      await run(delayedAlert(category: 'install_request', key: 'alertBodyAppInstalled')),
      isNull,
    );
    expect(
      await run(delayedAlert(category: 'tamper', key: 'alertBodyTamper', happenedAt: today)),
      isNull,
    );
  });
}

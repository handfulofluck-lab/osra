import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/core/phone_clock.dart';
import 'package:familyshield_parent/features/alerts/after_restore_text.dart';
import 'package:familyshield_parent/features/alerts/blocked_attempt_text.dart';
import 'package:familyshield_parent/features/alerts/late_crossing_text.dart';
import 'package:familyshield_parent/features/alerts/app_alert_presentation.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart' show formatAlertDetailTime;
import 'package:familyshield_parent/features/children/command_history_screen.dart' show formatCommandTime;
import 'package:familyshield_parent/features/children/consent_screen.dart' show formatConsentTime;
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart' show formatLastSeen;
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/push/background_push.dart' show buildWake;
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/sos_pressed_text.dart';
import 'package:familyshield_parent/widgets/time_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// UI/UX Bureau, 24 Dec 2026 (#1613, #2168): every time in the app follows the phone's 12 or 24-hour clock.
void main() {
  setUpAll(configureDateFormatting);

  final at = DateTime(2026, 11, 14, 21, 5);

  // The test clock is read together with the text size, which tells the app that a setting changed.
  void setClock(WidgetTester tester, bool use24) {
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = use24;
    tester.platformDispatcher.textScaleFactorTestValue = use24 ? 1.01 : 1;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<BuildContext> pump(WidgetTester tester, Locale locale, bool use24) async {
    setClock(tester, use24);
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const RememberPhoneClock(child: Scaffold()),
    ));
    await tester.pumpAndSettle();
    return tester.element(find.byType(Scaffold));
  }

  for (final use24 in [false, true]) {
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('$locale: every page writes one time the same way, 24-hour phone: $use24', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final context = await pump(tester, locale, use24);
        final l10n = AppLocalizations.of(context);
        final clock = phoneClockLabel(context, at);

        expect(phoneClockText(at, localeName: l10n.localeName, use24Hour: use24), clock,
            reason: 'a notification and a page write the same time');
        for (final shown in [
          formatLastSeen(context, at),
          formatConsentTime(context, at),
          formatCommandTime(context, at),
          formatAlertDetailTime(at, l10n: l10n, localeName: l10n.localeName, use24Hour: use24),
          accessResolvedLine(
            l10n: l10n,
            resolution: 'allowed',
            identity: (name: 'Maps', installed: null, packageFallback: false),
            use24Hour: use24,
            resolvedAt: at,
          ),
        ]) {
          expect(shown, contains(clock));
          expect(shown, isNot(matches(RegExp('[٠-٩۰-۹]'))));
        }
        if (locale.languageCode == 'en') expect(clock, contains(use24 ? '21:05' : '9:05\u00A0PM'));
      });
    }
  }

  // Mutant: show Flutter's own "P/M" in any of the four places that write a time.
  testWidgets('Malay writes PG and PTG, as a Malay phone does', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final context = await pump(tester, const Locale('ms'), false);
    final morning = DateTime(2026, 11, 14, 9, 5);

    expect(phoneClockLabel(context, morning), contains('9:05\u00A0PG'));
    expect(phoneClockLabel(context, at), contains('9:05\u00A0PTG'));
    expect(phoneClockText(at, localeName: 'ms', use24Hour: false), contains('9:05\u00A0PTG'));
    expect(formatTimeRequestTimestamp(context, at, now: at), contains('9:05\u00A0PTG'));

    showOsraTimeEntry(context, initial: TimeOfDay.fromDateTime(at));
    await tester.pumpAndSettle();
    expect(find.text('PG'), findsOneWidget);
    expect(find.text('PTG'), findsOneWidget);
    expect(find.textContaining('P/M'), findsNothing);
  });

  // A routine's own hours and the first setup use Flutter's picker. Mutant: call `showTimePicker` there.
  for (final (locale, afternoon) in [(const Locale('ms'), 'PTG'), (const Locale('en'), 'PM')]) {
    testWidgets('$locale: the time picker writes $afternoon', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final context = await pump(tester, locale, false);
      final picked = showPhoneTimePicker(context, TimeOfDay.fromDateTime(at));
      await tester.pumpAndSettle();
      expect(find.text(afternoon), findsOneWidget);
      expect(find.textContaining('P/M'), findsNothing);
      await tester.tap(find.text(MaterialLocalizations.of(context).okButtonLabel));
      await tester.pumpAndSettle();
      expect(await picked, const TimeOfDay(hour: 21, minute: 5));
    });
  }

  test('no page calls the picker of Flutter directly', () {
    final found = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') && RegExp(r'\bshowTimePicker\(').hasMatch(file.readAsStringSync())) file.path,
    ];
    expect(found, [endsWith('widgets/time_entry.dart')]);
  });

  group('a notification is written without a screen', () {
    // Mutant: read the setting from the engine in the background, where Android answers "12-hour" on every phone.
    testWidgets('the app saves the clock of the phone, and saves it again when it changes', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(savedPhoneUses24Hour(prefs), isTrue, reason: 'before the first save, the clock it always had');

      await pump(tester, const Locale('en'), false);
      expect(savedPhoneUses24Hour(prefs), isFalse);

      setClock(tester, true);
      await tester.pumpAndSettle();
      expect(savedPhoneUses24Hour(prefs), isTrue);
    });

    // Mutant: leave `use24Hour` out of either call in `buildWake`.
    for (final (use24, clock) in [(false, '9:05\u00A0PM'), (true, '21:05')]) {
      testWidgets('the background wake uses the saved clock, 24-hour phone: $use24', (tester) async {
        SharedPreferences.setMockInitialValues({'app_locale': 'en', kPhoneUses24HourKey: use24});
        final wake = await tester.runAsync(buildWake);

        final late = Alert.fromJson({
          'id': 'a',
          'childId': 'c',
          'category': 'tamper',
          'severity': 'warning',
          'title': '',
          'body': '',
          'createdAt': at.toUtc().toIso8601String(),
        });
        expect(wake!.lateLine!(NotificationDelivery(alert: late, createdAt: at)), contains(clock));

        final restart = Alert.fromJson({
          'id': 'b',
          'childId': 'c',
          'category': 'device_restarted',
          'severity': 'warning',
          'title': '',
          'body': '',
          'createdAt': at.toUtc().toIso8601String(),
          'metadata': {
            'bodyKey': 'alertBodyDeviceRestarted',
            'bodyParams': {'model': 'Pixel 9', 'bootedAt': at.toUtc().toIso8601String(), 'gapMinutes': 5},
          },
        });
        expect(wake.toVisible(restart).body, contains(clock));
      });
    }
  });

  // Texts that came with other changes: grouped attempts (#2517), the SOS time (#2027), a late crossing (#2325) and
  // the message after a restore (#2459). Mutant: leave `use24Hour` out of any of them.
  for (final use24 in [false, true]) {
    testWidgets('alert texts follow the phone, 24-hour phone: $use24', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final day = DateTime(2026, 12, 29);
      Alert alert(String category, {Map<String, dynamic> metadata = const {}, DateTime? last, int attempts = 1}) =>
          Alert.fromJson({
            'id': 'a',
            'childId': 'c',
            'category': category,
            'severity': 'warning',
            'title': '',
            'body': '',
            'createdAt': day.add(const Duration(hours: 13, minutes: 11)).toUtc().toIso8601String(),
            if (last != null) 'lastActivityAt': last.toUtc().toIso8601String(),
            'attemptCount': attempts,
            'metadata': metadata,
          });
      final now = day.add(const Duration(hours: 23));
      for (final locale in AppLocalizations.supportedLocales) {
        final context = await pump(tester, locale, use24);
        final l10n = AppLocalizations.of(context);
        final later = day.add(const Duration(hours: 13, minutes: 20));
        final clock = phoneClockLabel(context, later);
        final created = phoneClockLabel(context, day.add(const Duration(hours: 13, minutes: 11)));
        final grouped = blockedAttemptCountLine(context, alert('app_blocked', last: later, attempts: 4));
        expect(grouped, contains(clock), reason: '$locale');
        final recorded = l10n.alertDetailRecorded(formatAlertDetailTime(alert('app_blocked').createdAt!,
            l10n: l10n, localeName: l10n.localeName, use24Hour: use24, now: now));
        expect(recorded, contains(created), reason: '$locale');
        if (locale.languageCode == 'en') {
          expect(grouped, '4 times · last \u2068${use24 ? '13:20' : '1:20\u00A0PM'}\u2069');
          expect(recorded, 'Recorded by OSRA at \u2068${use24 ? '13:11' : '1:11\u00A0PM'}\u2069');
        }

        final pressed = alert('sos', metadata: {'sosPressedAt': later.toUtc().toIso8601String()});
        expect(sosPressedText(pressed, l10n: l10n, use24Hour: use24, now: now), contains(clock), reason: '$locale');
        expect(sosPressedBanner(pressed, l10n: l10n, use24Hour: use24, now: now), contains(clock), reason: '$locale');

        final crossed = alert('geofence', metadata: {
          'bodyKey': 'alertBodyGeofenceEnter',
          'crossedAt': later.toUtc().toIso8601String(),
        });
        expect(withCrossingTime(context, crossed, 'X', now: now), contains(clock), reason: '$locale');

        final restored = afterRestoreBody({
          'from': '2026-12-26T22:30:00.000Z',
          'to': '2026-12-27T09:20:00.000Z',
          'timeZone': 'Asia/Dubai',
        }, l10n, l10n.localeName, use24Hour: use24);
        expect(restored, contains(clock), reason: '$locale, 13:20 in the family\'s zone');
        if (locale.languageCode == 'ms' && !use24) expect(clock, contains('1:20\u00A0PTG'));
      }
    });
  }

  test('no page writes a fixed 24-hour time', () {
    final fixed = RegExp(r"add_Hms?\(|DateFormat\.Hms?\(|DateFormat\('[^']*HH:mm");
    final found = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') && fixed.hasMatch(file.readAsStringSync())) file.path,
    ];
    expect(found, isEmpty, reason: 'use phoneClockLabel, phoneDayAndClock or phoneClockText');
  });
}

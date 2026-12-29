import 'dart:convert';
import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart' show kSupportedLanguageCodes;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_api_client.dart';

/// The app's half of the message after a restore from a backup (osra#2459).
void main() {
  setUpAll(initializeDateFormatting);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // What `raiseNotice` in services/api/src/lib/restoreMessage.ts sends.
  Map<String, dynamic> alertJson([Map<String, dynamic> params = const {}]) => {
        'id': 'al-restore-1',
        'childId': null,
        'severity': 'warning',
        'category': 'after_restore',
        'title': 'SERVER ENGLISH TITLE',
        'body': 'SERVER ENGLISH BODY',
        'createdAt': '2026-12-28T06:00:00.000Z',
        'acknowledged': false,
        'metadata': {
          'bodyKey': 'alertBodyAfterRestoreCheckSettings',
          'bodyParams': {
            'from': '2026-12-26T22:30:00.000Z',
            'to': '2026-12-27T09:05:00.000Z',
            'timeZone': 'Asia/Dubai',
            'notifications': true,
            'datesOfBirth': true,
            ...params,
          },
        },
      };

  String body(String code, [Map<String, dynamic> params = const {}]) => formatGeneralAlertBody(
        Alert.fromJson(alertJson(params)),
        l10n: lookupAppLocalizations(Locale(code)),
        localeName: code,
      );

  test('the words are the email\'s, in every language', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = lookupAppLocalizations(Locale(code));
      final email = jsonDecode(File('../../services/api/data/email-l10n/$code.json').readAsStringSync()) as Map<String, dynamic>;
      expect(l10n.alertTitleFor('after_restore', 'SERVER ENGLISH TITLE', isEnglish: code == 'en'), email['afterRestoreTitle'], reason: code);
      expect(l10n.alertCategory('after_restore'), email['afterRestoreTitle'], reason: code);
      expect(l10n.alertBodyAfterRestoreCheckSettings('{from}', '{to}'), email['afterRestoreBody'], reason: code);
      expect(l10n.alertAfterRestoreTime('', '{timeZone}'), email['sosZoneSuffix'], reason: code);
      final lines = body(code).split('\n\n');
      expect(lines.skip(1), [
        email['afterRestoreRules'],
        email['afterRestoreNotifications'],
        email['afterRestoreBirthDates'],
        email['afterRestoreDevices'],
      ], reason: code);
      expect(l10n.alertAfterRestoreDevices, contains(l10n.pairADevice), reason: '$code names the button as it is in the app');
    }
  });

  // Mutant: isolate the name only. At 200 % text it breaks after the slash.
  test('a short time zone name stays in one piece, a long one may break after a slash', () {
    expect(ltrIsolateZone('Asia/Dubai'), '\u2066Asia/\u2060Dubai\u2069');
    expect(ltrIsolateZone('Asia/Kuala_Lumpur'), contains('\u2060'));
    expect(ltrIsolateZone('America/Argentina/Buenos_Aires'), '\u2066America/Argentina/Buenos_Aires\u2069');
    expect(ltrIsolateZone('UTC'), '\u2066UTC\u2069');
  });

  test('both times are the family\'s, with the zone named', () {
    String first(String code, [Map<String, dynamic> params = const {}]) => body(code, params).split('\n\n').first;
    expect(first('en'), contains('between 27 Dec 2026, \u206802:30\u2069 (\u2066Asia/\u2060Dubai\u2069) and 27 Dec 2026, \u206813:05\u2069 (\u2066Asia/\u2060Dubai\u2069)'));
    // "day" stands before each time, so the name of the day follows.
    expect(first('ar'), contains('بين يوم الأحد 27 ديسمبر 2026 في \u206802:30\u2069 بتوقيت \u2066Asia/\u2060Dubai\u2069'));
    for (final code in kSupportedLanguageCodes) {
      expect(first(code), contains(code == 'id' ? '\u206802.30\u2069' : '\u206802:30\u2069'), reason: code);
      expect(first(code), contains(code == 'id' ? '\u206813.05\u2069' : '\u206813:05\u2069'), reason: code);
      expect(first(code), isNot(matches(RegExp('[٠-٩۰-۹]'))), reason: code);
    }
    expect(first('en', {'timeZone': 'Not/AZone'}), contains('26 Dec 2026, \u206822:30\u2069 (\u2066UTC\u2069)'));
  });

  test('a line the server leaves out stays out', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(body('en', {'notifications': false}).split('\n\n').skip(1),
        [l10n.alertAfterRestoreRules, l10n.alertAfterRestoreBirthDates, l10n.alertAfterRestoreDevices]);
    expect(body('en', {'datesOfBirth': false}).split('\n\n').skip(1),
        [l10n.alertAfterRestoreRules, l10n.alertAfterRestoreNotifications, l10n.alertAfterRestoreDevices]);
  });

  test('without readable times the server\'s own text is shown', () {
    for (final code in kSupportedLanguageCodes) {
      expect(body(code, {'from': 'x'}), 'SERVER ENGLISH BODY', reason: code);
    }
  });

  for (final (p14, children) in [(true, 1), (false, 1), (true, 2), (true, 0)]) {
    final target = children == 1 ? 'that child\'s page' : 'Home';
    testWidgets('from the list to the alert, and with $children children its button opens $target (new list: $p14)', (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final router = GoRouter(initialLocation: '/alerts', routes: appRoutes);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient({
            ...standardRoutes(familyMe: {
              ...familyMeTwoChildren(),
              'children': (familyMeTwoChildren()['children'] as List).take(children).toList(),
            }),
            'GET /v1/alerts': (_) => {
                  'items': [alertJson()],
                  'meta': {'total': 1, 'page': 1, 'limit': 20},
                },
            'GET /v1/access-requests': (_) => {'requests': []},
          })),
          p14AlertsEnabledProvider.overrideWithValue(p14),
        ],
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Please check your family's settings").first);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDetailScreen), findsOneWidget);
      expect(find.textContaining('We had to restore OSRA from a backup.'), findsOneWidget);
      await tester.tap(find.text('Check settings'));
      await tester.pumpAndSettle();
      if (children != 1) {
        expect(find.byType(DashboardScreen), findsOneWidget);
        expect(find.byType(AlertDetailScreen), findsNothing);
        return;
      }
      expect(tester.widget<ChildDetailScreen>(find.byType(ChildDetailScreen)).childId, 'child-1');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDetailScreen), findsOneWidget);
    });
  }
}

// #1646: Play Protect walkthrough card (pairing + update-waiting), PendingUpdate model parsing,
// and localized update_declined / update_overdue alert rendering across all 7 locales,
// Light/Dark, LTR/RTL, and 390/100 + 320/200 bounds.
//
// Mutants caught:
// - M1: Drop `pendingUpdate` parsing in `DeviceSetup.fromJson` -> model parsing test fails.
// - M2: Remove `alertBodyUpdateDeclined` or `alertBodyUpdateOverdue` from `formatGeneralAlertBody`
//   or `parameterizedNonEnglishFailClosed` -> 7-locale zero-English-leak / fail-closed test fails.
// - M3: Hide version badges or step labels in `PlayProtectUpdateCard` -> widget assertions fail.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';

void main() {
  // The card exists only in builds that go with OSRA Kids Full.
  setUp(() => debugFullChildHelp = true);
  tearDown(() => debugFullChildHelp = false);

  late Map<String, AppLocalizations> catalogs;

  setUpAll(() async {
    catalogs = {
      for (final code in kSupportedLanguageCodes)
        code: await AppLocalizations.delegate.load(Locale(code)),
    };
  });

  group('#1646 PendingUpdate model parsing', () {
    test('parses valid pendingUpdate and rejects non-newer builds', () {
      final setup = DeviceSetup.fromJson({
        'reportedAt': '2026-12-11T05:00:00.000Z',
        'stale': false,
        'features': <String, dynamic>{},
        'missing': <dynamic>[],
        'pendingUpdate': {
          'currentBuild': 1688,
          'readyBuild': 1719,
          'detectedAt': '2026-12-10T05:00:00.000Z',
        },
      });
      expect(setup.pendingUpdate, isNotNull);
      expect(setup.pendingUpdate!.currentBuild, 1688);
      expect(setup.pendingUpdate!.readyBuild, 1719);
      expect(setup.pendingUpdate!.detectedAt, DateTime.utc(2026, 12, 10, 5));

      final invalid = DeviceSetup.fromJson({
        'reportedAt': '2026-12-11T05:00:00.000Z',
        'stale': false,
        'pendingUpdate': {'currentBuild': 1719, 'readyBuild': 1719},
      });
      expect(invalid.pendingUpdate, isNull);
    });
  });

  group('#1646 update_declined and update_overdue localization across all 7 locales', () {
    Alert makeAlert(String bodyKey, String tamperType, {String? childName}) => Alert(
          id: 'alert-$bodyKey',
          childId: 'child-1',
          severity: 'warning',
          category: 'update_declined',
          title: 'SERVER ENGLISH TITLE',
          body: 'SERVER ENGLISH BODY',
          metadata: {
            'type': tamperType,
            'bodyKey': bodyKey,
            'bodyParams': {if (childName != null) 'childName': childName},
          },
        );

    test('renders localized title, category, and bidi-isolated body in all 7 locales with zero raw codes', () {
      for (final (bodyKey, tamperType) in const [
        ('alertBodyUpdateDeclined', 'update_declined'),
        ('alertBodyUpdateOverdue', 'update_overdue'),
      ]) {
        final alert = makeAlert(bodyKey, tamperType, childName: 'Zayd');
        final enBody = formatGeneralAlertBody(alert, l10n: catalogs['en']!, localeName: 'en');
        expect(enBody, contains('Zayd'));
        expect(enBody, isNot(contains('STATUS_FAILURE')));
        expect(enBody, isNot('SERVER ENGLISH BODY'));

        for (final code in kSupportedLanguageCodes) {
          final l10n = catalogs[code]!;
          final cat = l10n.alertCategory('update_declined');
          expect(cat, isNot('update_declined'), reason: '$code category fell through');
          final title = l10n.alertTitleFor(
            'update_declined',
            alert.title,
            isEnglish: code == 'en',
            tamperType: tamperType,
          );
          expect(title, isNot('SERVER ENGLISH TITLE'), reason: '$code title leaked');
          final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
          expect(body, contains('\u2068Zayd\u2069'), reason: '$code missing FSI bidi isolation');
          if (code != 'en') {
            expect(body, isNot(enBody), reason: '$code matched English');
            expect(body, isNot('SERVER ENGLISH BODY'), reason: '$code leaked server English');
          }
        }
      }
    });

    test('fails closed on non-English locales when childName param is missing', () {
      for (final bodyKey in const ['alertBodyUpdateDeclined', 'alertBodyUpdateOverdue']) {
        final missingParam = makeAlert(bodyKey, 'update_declined');
        for (final code in kSupportedLanguageCodes.where((c) => c != 'en')) {
          final out = formatGeneralAlertBody(
            missingParam,
            l10n: catalogs[code]!,
            localeName: code,
          );
          expect(out, isEmpty, reason: '$code $bodyKey must fail closed when childName missing');
        }
      }
    });
  });

  group('#1646 PlayProtectUpdateCard layout, animation, light/dark, LTR/RTL, 390/100 & 320/200', () {
    Future<void> pumpCard(
      WidgetTester tester, {
      required Widget card,
      required Locale locale,
      required Brightness brightness,
      required Size size,
      required double textScale,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: card,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    testWidgets('updateWaiting card shows child name, installed vs ready build, and advances steps cleanly', (tester) async {
      const pending = PendingUpdate(currentBuild: 1688, readyBuild: 1719);
      await pumpCard(
        tester,
        card: const PlayProtectUpdateCard.updateWaiting(
          childName: 'Zayd',
          pendingUpdate: pending,
        ),
        locale: const Locale('en'),
        brightness: Brightness.light,
        size: const Size(390, 844),
        textScale: 1.0,
      );

      expect(find.byKey(const ValueKey('playProtectUpdateWaitingCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('playProtectCurrentVersion')), findsOneWidget);
      expect(find.byKey(const ValueKey('playProtectReadyVersion')), findsOneWidget);
      expect(find.textContaining('1688'), findsOneWidget);
      expect(find.textContaining('1719'), findsOneWidget);
      expect(find.textContaining('Zayd'), findsOneWidget);

      // Step timer advances cleanly through all 3 animation steps and settles without hanging.
      await tester.pump(const Duration(milliseconds: 1900));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 1900));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    for (final locale in const [Locale('en'), Locale('ar'), Locale('ur')]) {
      for (final brightness in const [Brightness.light, Brightness.dark]) {
        for (final (width, scale, label) in const [
          (390.0, 1.0, '390/100'),
          (320.0, 2.0, '320/200'),
        ]) {
          testWidgets(
            'zero overflow on pairing + waiting cards (${locale.languageCode} ${brightness.name} $label)',
            (tester) async {
              const pending = PendingUpdate(currentBuild: 1688, readyBuild: 1719);
              await pumpCard(
                tester,
                card: const Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PlayProtectUpdateCard.pairing(childName: 'Zayd'),
                    SizedBox(height: 16),
                    PlayProtectUpdateCard.updateWaiting(
                      childName: 'Zayd',
                      pendingUpdate: pending,
                    ),
                  ],
                ),
                locale: locale,
                brightness: brightness,
                size: Size(width, 900),
                textScale: scale,
              );
              expect(find.byKey(const ValueKey('playProtectPairingCard')), findsOneWidget);
              expect(find.byKey(const ValueKey('playProtectUpdateWaitingCard')), findsOneWidget);
            },
          );
        }
      }
    }

    testWidgets(
      'PhoneSetupSection renders PlayProtectUpdateCard.updateWaiting only when setup.pendingUpdate is present',
      (tester) async {
        Device makeDevice({required bool withPending}) => Device.fromJson({
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Redmi 15C',
              'osVersion': '15',
              'status': 'online',
              'batteryPct': 80,
              'setupCompletedAt': '2026-12-10T09:00:00.000Z',
              'setup': {
                'reportedAt': '2026-12-11T09:00:00.000Z',
                'stale': false,
                'features': <String, String>{'lock_screen': 'ready'},
                'missing': <String>[],
                if (withPending)
                  'pendingUpdate': {
                    'currentBuild': 1688,
                    'readyBuild': 1719,
                    'detectedAt': '2026-12-10T08:00:00.000Z',
                  },
              },
            });

        await pumpCard(
          tester,
          card: PhoneSetupSection(
            device: makeDevice(withPending: true),
            childName: 'Zayd',
          ),
          locale: const Locale('en'),
          brightness: Brightness.light,
          size: const Size(390, 900),
          textScale: 1.0,
        );
        expect(find.byKey(const ValueKey('playProtectUpdateWaitingCard')), findsOneWidget);
        expect(find.textContaining('1688'), findsOneWidget);
        expect(find.textContaining('1719'), findsOneWidget);

        await pumpCard(
          tester,
          card: PhoneSetupSection(
            device: makeDevice(withPending: false),
            childName: 'Zayd',
          ),
          locale: const Locale('en'),
          brightness: Brightness.light,
          size: const Size(390, 900),
          textScale: 1.0,
        );
        expect(find.byKey(const ValueKey('playProtectUpdateWaitingCard')), findsNothing);
      },
    );
  });
}

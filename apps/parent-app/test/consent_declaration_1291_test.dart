import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/consent_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1291 (Karim 11 Dec, UI/UX Bureau 7628506327): consent is recorded as the parent's declaration.
///
/// The behaviour rows for the re-grant dialog (unticked, button off, nothing posted, then
/// `checkbox_attestation`) live in `consent_test.dart`, and the add-child dialog's in
/// `content_safety_test.dart`. This file holds the record-label rows and the Bureau's frames.
///
/// Mutants these rows are written to fail on:
/// - Show the stored method's old label for an old record (`sms_plus`, `kba`, `face_match`,
///   `credit_card`) in the record card or in the history → rows 1 and 2.
/// - Show the raw wire code (`checkbox_attestation`) → row 1.
Map<String, dynamic> _family() {
  final me = familyMeTwoChildren();
  (me['parent'] as Map<String, dynamic>)['role'] = 'owner';
  return me;
}

/// A new record made by the tick-box, with an older `sms_plus` record behind it.
Map<String, dynamic> _newAndOld() => consentStatusPayload(records: [
      consentRecordJson(id: 'consent-2', method: 'checkbox_attestation', grantedAt: DateTime.utc(2026, 12, 11)),
      consentRecordJson(id: 'consent-1', method: 'sms_plus', grantedAt: DateTime.utc(2026, 9, 1)),
    ]);

Map<String, dynamic> _expired() => consentStatusPayload(
      active: false,
      reason: 'parental_consent_required',
      records: [consentRecordJson(expiresAt: DateTime.utc(2026, 12, 1))],
    );

Widget _app(FakeApiClient api, {Locale locale = const Locale('en'), bool dark = false}) => ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        darkTheme: withFrameFonts(AppTheme.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
        home: const ConsentScreen(childId: 'child-1'),
      ),
    );

FakeApiClient _api(Map<String, dynamic> status) => FakeApiClient({
      ...standardRoutes(familyMe: _family()),
      'GET /v1/family/children/child-1/consent': (_) => status,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  testWidgets('#1291 1: a new record and an old sms_plus record both read "Declared by parent"', (tester) async {
    tall(tester);
    await tester.pumpWidget(_app(_api(_newAndOld())));
    await tester.pumpAndSettle();
    // Once as the current record's method, once in the history line of the older record.
    expect(find.text('Declared by parent'), findsOneWidget);
    expect(find.textContaining('Declared by parent · granted'), findsOneWidget);
    expect(find.textContaining('Text message'), findsNothing);
    expect(find.textContaining('checkbox_attestation'), findsNothing);
    expect(find.textContaining('sms_plus'), findsNothing);
  });

  for (final method in const ['sms_plus', 'kba', 'face_match', 'credit_card']) {
    testWidgets('#1291 2: an old $method record is shown as the parent\'s declaration', (tester) async {
      tall(tester);
      await tester.pumpWidget(_app(_api(consentStatusPayload(records: [consentRecordJson(method: method)]))));
      await tester.pumpAndSettle();
      expect(find.text('Declared by parent'), findsOneWidget);
      for (final old in const ['Text message', 'Knowledge-based', 'Face match', 'Credit card']) {
        expect(find.textContaining(old), findsNothing);
      }
      expect(find.textContaining(method), findsNothing);
    });
  }

  // Frames for the UI/UX Bureau: the re-grant dialog unticked (button off) and ticked, and the consent
  // screen with a new record over an old `sms_plus` one; EN and AR, light and dark, 390 and 320 at 200%.
  for (final state in const ['dialog-unticked', 'dialog-ticked', 'records']) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final dark in const [false, true]) {
        for (final narrow in const [false, true]) {
          final name = '$state-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1291 frame $name', (tester) async {
            tester.view.physicalSize = narrow ? const Size(320, 1800) : const Size(390, 1100);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            await tester.pumpWidget(
                _app(_api(state == 'records' ? _newAndOld() : _expired()), locale: locale, dark: dark));
            await tester.pumpAndSettle();
            if (state != 'records') {
              final grant = find.byKey(const ValueKey('consentGrantButton'));
              await tester.ensureVisible(grant);
              await tester.pumpAndSettle();
              await tester.tap(grant);
              await tester.pumpAndSettle();
              final confirm = find.byKey(const ValueKey('consentGrantConfirm'));
              expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
              if (state == 'dialog-ticked') {
                await tester.tap(find.byKey(const ValueKey('guardianDeclaration')));
                await tester.pumpAndSettle();
                expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
              }
            }
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1291-$name.png');
          });
        }
      }
    }
  }
}

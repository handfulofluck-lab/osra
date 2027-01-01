import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/features/children/birth_date_field.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'consent_boxes.dart';
import 'birth_date_picker.dart';
import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1372 frames for the UI/UX Bureau: the add-child form asking for a date of birth, empty, filled, in error and with the calendar on its years and on a month,
/// in EN and AR at 320 px with 200% text. Each row asserts the state it draws.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pump(WidgetTester tester, FakeApiClient api, Widget child,
      {Locale locale = const Locale('en'), double textScale = 1}) async {
    tester.view.physicalSize = Size(320, textScale == 1 ? 1000 : 1400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 23)),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: child,
      ),
    ));
    await tester.pumpAndSettle();
  }

  const field = ValueKey('p04ChildBirthDate');
  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final state in ['empty', 'filled', 'error', 'years', 'days']) {
      testWidgets('#1372 frame $state ${locale.languageCode} 320 px 200%', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        await pump(
          tester,
          FakeApiClient(standardRoutes()),
          Scaffold(
            appBar: AppBar(title: Text(l10n.p04AddTitle)),
            body: AddChildP04Form(jurisdiction: 'EU', onCreated: (_) {}),
          ),
          locale: locale,
          textScale: 2,
        );
        if (state != 'empty') {
          await tester.enterText(
              find.byKey(const ValueKey('p04ChildName')), locale.languageCode == 'ar' ? 'سارة' : 'Alex');
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
        }
        switch (state) {
          case 'filled':
            await pickBirthDate(tester, field, DateTime(2015, 6, 15));
          case 'error':
            await tester.ensureVisible(find.byKey(const ValueKey('p04Submit')));
            await tester.tap(find.byKey(const ValueKey('p04Submit')));
          case 'years':
            await tester.tap(find.byKey(field));
          case 'days':
            // September is the longest month name in English.
            await openBirthMonth(tester, field, DateTime(2015, 9, 15));
            await tester.tap(find.descendant(of: find.byType(BirthDateDialog), matching: find.text('15')));
        }
        await tester.pumpAndSettle();
        expect(find.byType(BirthDateDialog), state == 'years' || state == 'days' ? findsOneWidget : findsNothing);
        if (state == 'years' || state == 'days') {
          // Mutant: allow typing again and the pencil is back. OSRA's own word for Cancel, not Flutter's.
          expect(find.byIcon(Icons.edit_outlined), findsNothing);
          expect(find.text(l10n.cancel), findsOneWidget);
          // Mutant: drop the text size limit and days 10 to 31 lose a digit.
          for (final text in tester.renderObjectList<RenderParagraph>(
              find.descendant(of: find.byType(CalendarDatePicker), matching: find.byType(RichText)))) {
            final words = text.text.toPlainText();
            expect(text.didExceedMaxLines, isFalse, reason: '"$words" is cut');
            final whole = TextPainter(text: text.text, textDirection: text.textDirection, textScaler: text.textScaler, maxLines: 1)
              ..layout();
            expect(text.size.width, greaterThanOrEqualTo(whole.width - 0.5), reason: '"$words" is cut');
            whole.dispose();
          }
        }
        expect(find.text(l10n.birthDateRequired), state == 'error' ? findsOneWidget : findsNothing);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '1372-birth-date-$state-${locale.languageCode}-320-200.png');
      });
    }
  }

  // Mutant: fall back to today in the dialog and an empty field posts a baby again.
  testWidgets('the older dashboard dialog shows the same error and sends nothing', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final api = FakeApiClient(standardRoutes());
    await pump(tester, api, const Scaffold(body: AddChildDialog()));
    await tickConsentBoxes(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.continueLabel));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, l10n.childNameLabel), 'Alex');
    await tester.tap(find.widgetWithText(FilledButton, l10n.addChild));
    await tester.pumpAndSettle();
    expect(find.text(l10n.birthDateRequired), findsOneWidget);
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
  });
}

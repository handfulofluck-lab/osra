import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/reports/usage_history_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1842: Parent UsageHistoryScreen rendering of optional `archiveTail`
/// (pre-cutover partial UTC day) and shared `frame_capture.dart` Western-digit
/// Arabic date formatting (`configureDateFormatting()`).
///
/// Mutants:
/// - Omit `archiveTail` tile or merge its minutes into the matching local day ->
///   fails separate-row & local-total assertions.
/// - Render an extra row when an older server omits `archiveTail` -> fails
///   legacy-server absence assertion.
/// - Remove `await configureDateFormatting()` from `loadFrameFonts()` ->
///   Arabic frame dates revert to Arabic-Indic digits (`[\u0660-\u0669]`) and fail.
Future<void> _loadFontsWithArabicFallback() async {
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) {
      final loader = FontLoader('NotoNaskhArabic');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
      return;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFontsWithArabicFallback);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  FakeApiClient apiWithUsage(Map<String, dynamic> usageBody) => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/usage': (_) => usageBody,
        'GET /v1/reports/web': (_) => {'childId': 'child-1', 'days': 7, 'items': const []},
      });

  Map<String, dynamic> laSharedDatePayload({required bool includeTail}) => {
        'childId': 'child-1',
        'days': 3,
        'totalMinutes': includeTail ? 212 : 187,
        'series': [
          {'day': '2026-12-12', 'minutes': 40, 'apps': const []},
          {'day': '2026-12-13', 'minutes': 97, 'apps': const []},
          {'day': '2026-12-14', 'minutes': 50, 'apps': const []},
        ],
        'archiveOverlaps': const [],
        if (includeTail)
          'archiveTail': {
            'utcDate': '2026-12-13',
            'minutes': 25,
            'apps': const [
              {'app': 'com.youtube', 'minutes': 15},
              {'app': 'com.chrome', 'minutes': 10},
            ],
            'basis': 'utc',
            'includedInSeries': false,
          },
      };

  Map<String, dynamic> dubaiDistinctDatePayload() => {
        'childId': 'child-1',
        'days': 3,
        'totalMinutes': 65,
        'series': [
          {'day': '2026-12-11', 'minutes': 30, 'apps': const []},
          {'day': '2026-12-12', 'minutes': 25, 'apps': const []},
          {'day': '2026-12-13', 'minutes': 10, 'apps': const []},
        ],
        'archiveOverlaps': const [],
        'archiveTail': {
          'utcDate': '2026-12-12',
          'minutes': 25,
          'apps': const [
            {'app': 'com.youtube', 'minutes': 25},
          ],
          'basis': 'utc',
          'includedInSeries': true,
        },
      };

  Map<String, dynamic> kiritimatiFullDayOverlapPayload() => {
        'childId': 'child-1',
        'days': 3,
        'totalMinutes': 70,
        'series': [
          {'day': '2026-12-11', 'minutes': 15, 'apps': const []},
          {'day': '2026-12-12', 'minutes': 25, 'apps': const []},
          {'day': '2026-12-13', 'minutes': 10, 'apps': const []},
        ],
        'archiveOverlaps': const [
          {'day': '2026-12-11', 'minutes': 20},
        ],
        'archiveTail': {
          'utcDate': '2026-12-12',
          'minutes': 25,
          'apps': const [
            {'app': 'com.youtube', 'minutes': 25},
          ],
          'basis': 'utc',
          'includedInSeries': true,
        },
      };

  test('usageArchiveTailLabel matches Bureau-approved wording across all 7 locales', () {
    expect(lookupAppLocalizations(const Locale('en')).usageArchiveTailLabel, 'Before time zone update');
    expect(lookupAppLocalizations(const Locale('ar')).usageArchiveTailLabel, 'قبل تحديث المنطقة الزمنية');
    expect(lookupAppLocalizations(const Locale('fr')).usageArchiveTailLabel, 'Avant la mise à jour du fuseau horaire');
    expect(lookupAppLocalizations(const Locale('id')).usageArchiveTailLabel, 'Sebelum pembaruan zona waktu');
    expect(lookupAppLocalizations(const Locale('ms')).usageArchiveTailLabel, 'Sebelum kemas kini zon masa');
    expect(lookupAppLocalizations(const Locale('tr')).usageArchiveTailLabel, 'Saat dilimi güncellemesinden önce');
    expect(lookupAppLocalizations(const Locale('ur')).usageArchiveTailLabel, 'ٹائم زون اپ ڈیٹ سے پہلے');
  });

  testWidgets('omits archiveTail row when older server response has no archiveTail', (tester) async {
    final api = apiWithUsage(laSharedDatePayload(includeTail: false));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: withFrameFonts(AppTheme.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const UsageHistoryScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('usageDay-2026-12-13')), findsOneWidget);
    expect(find.byKey(const ValueKey('usageDay-utc-2026-12-13')), findsNothing);
    expect(find.byKey(const ValueKey('usageBar-utc-2026-12-13')), findsNothing);
    expect(find.text('Before time zone update'), findsNothing);
    expect(find.text('97 min'), findsOneWidget);
    expect(find.text('25 min'), findsNothing);
  });

  testWidgets('Dubai: relabels existing Dec 12 UTC row in place with usageDay-utc-2026-12-12 when includedInSeries is true', (tester) async {
    final api = apiWithUsage(dubaiDistinctDatePayload());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: withFrameFonts(AppTheme.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const UsageHistoryScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tailRow = find.byKey(const ValueKey('usageDay-utc-2026-12-12'));
    final localRow = find.byKey(const ValueKey('usageDay-2026-12-13'));
    expect(tailRow, findsOneWidget);
    expect(localRow, findsOneWidget);
    expect(find.byKey(const ValueKey('usageBar-utc-2026-12-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('usageBar-2026-12-12')), findsNothing);
    // Mutant: rendering both usageDay-2026-12-12 and usageDay-utc-2026-12-12 shows 25 min twice.
    expect(find.byKey(const ValueKey('usageDay-2026-12-12')), findsNothing);
    expect(find.text('25 min'), findsOneWidget);
    expect(find.descendant(of: tailRow, matching: find.text('Before time zone update')), findsOneWidget);
    expect(find.descendant(of: localRow, matching: find.text('10 min')), findsOneWidget);
    expect(find.textContaining('65'), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    testWidgets(
      'renders separate translated archiveTail row without altering local day total at 320x568 @ 2.0x ($lang)',
      (tester) async {
        final api = apiWithUsage(laSharedDatePayload(includeTail: true));
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              locale: locale,
              theme: withFrameFonts(AppTheme.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                ),
                child: Directionality(
                  textDirection: locale.languageCode == 'ar'
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  child: RepaintBoundary(
                    key: const ValueKey('frameRoot'),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
              home: const UsageHistoryScreen(childId: 'child-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = lookupAppLocalizations(locale);
        final localRow = find.byKey(const ValueKey('usageDay-2026-12-13'));
        final tailRow = find.byKey(const ValueKey('usageDay-utc-2026-12-13'));

        expect(find.byKey(const ValueKey('usageBar-2026-12-13')), findsOneWidget);
        expect(find.byKey(const ValueKey('usageBar-utc-2026-12-13')), findsOneWidget);
        expect(find.textContaining('212'), findsOneWidget);

        // Scroll until localRow is built, then align it cleanly near the top of the scrollable
        // viewport so BOTH local Dec 13 (97m) and the archive tail row beneath it (25m,
        // Before time zone update) appear together in full with zero top clipping.
        await tester.scrollUntilVisible(
          localRow,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(localRow),
          alignment: 0.05,
        );
        await tester.pumpAndSettle();

        expect(localRow, findsOneWidget);
        expect(tailRow, findsOneWidget);
        expect(find.descendant(of: localRow, matching: find.text(l10n.minutesShort(97))), findsOneWidget);
        expect(find.descendant(of: tailRow, matching: find.text(l10n.minutesShort(25))), findsOneWidget);
        expect(find.descendant(of: tailRow, matching: find.text(l10n.usageArchiveTailLabel)), findsOneWidget);
        // Never merged into local Dec 13 (97 + 25 = 122 must not appear).
        expect(find.textContaining('122'), findsNothing);

        if (lang == 'ar') {
          // Verify configureDateFormatting() in loadFrameFonts() keeps Western digits (0-9) in AR dates.
          final allTexts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' ');
          expect(RegExp(r'[\u0660-\u0669]').hasMatch(allTexts), isFalse,
              reason: 'AR usage history frame must use Western digits, not Arabic-Indic: $allTexts');
          expect(allTexts, contains('13'));
        }

        await maybeCaptureFrame(tester, '1842-usage-archive-tail-$lang-320-200.png');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Option A full-day archiveOverlaps (Kiritimati -> UTC-12): shows same date twice (local + Before time zone update) with distinct utc keys at 320x568 @ 2.0x ($lang)',
      (tester) async {
        final api = apiWithUsage(kiritimatiFullDayOverlapPayload());
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              locale: locale,
              theme: withFrameFonts(AppTheme.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                ),
                child: Directionality(
                  textDirection: locale.languageCode == 'ar'
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  child: RepaintBoundary(
                    key: const ValueKey('frameRoot'),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
              home: const UsageHistoryScreen(childId: 'child-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = lookupAppLocalizations(locale);
        final localDec11 = find.byKey(const ValueKey('usageDay-2026-12-11'));
        final utcDec11 = find.byKey(const ValueKey('usageDay-utc-2026-12-11'));
        final utcDec12Tail = find.byKey(const ValueKey('usageDay-utc-2026-12-12'));
        final localDec13 = find.byKey(const ValueKey('usageDay-2026-12-13'));

        expect(find.byKey(const ValueKey('usageBar-2026-12-11')), findsOneWidget);
        expect(find.byKey(const ValueKey('usageBar-utc-2026-12-11')), findsOneWidget);
        expect(find.byKey(const ValueKey('usageBar-utc-2026-12-12')), findsOneWidget);
        expect(find.byKey(const ValueKey('usageBar-2026-12-13')), findsOneWidget);
        expect(find.textContaining('70'), findsOneWidget);

        await tester.scrollUntilVisible(
          localDec11,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(localDec11),
          alignment: 0.05,
        );
        await tester.pumpAndSettle();

        expect(localDec11, findsOneWidget);
        expect(utcDec11, findsOneWidget);
        expect(utcDec12Tail, findsOneWidget);
        expect(localDec13, findsOneWidget);
        expect(find.descendant(of: localDec11, matching: find.text(l10n.minutesShort(15))), findsOneWidget);
        expect(find.descendant(of: utcDec11, matching: find.text(l10n.minutesShort(20))), findsOneWidget);
        expect(find.descendant(of: utcDec11, matching: find.text(l10n.usageArchiveTailLabel)), findsOneWidget);
        expect(find.descendant(of: utcDec12Tail, matching: find.text(l10n.minutesShort(25))), findsOneWidget);
        expect(find.descendant(of: localDec13, matching: find.text(l10n.minutesShort(10))), findsOneWidget);
        // Never merged into 35 min.
        expect(find.textContaining('35'), findsNothing);

        if (lang == 'ar') {
          final allTexts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' ');
          expect(RegExp(r'[\u0660-\u0669]').hasMatch(allTexts), isFalse,
              reason: 'AR overlap frame must use Western digits, not Arabic-Indic: $allTexts');
          expect(allTexts, contains('11'));
        }

        await maybeCaptureFrame(tester, '1842-archive-overlap-$lang-320-200.png');
        expect(tester.takeException(), isNull);
      },
    );
  }
}

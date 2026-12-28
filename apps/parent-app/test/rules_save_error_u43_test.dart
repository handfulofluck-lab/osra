import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'rules_editor_dirty.dart';

Future<void> _loadBundledFonts() async {
  final sep = Platform.pathSeparator;
  Directory? fontsDir;
  for (final rel in ['test${sep}fonts', 'apps${sep}parent-app${sep}test${sep}fonts']) {
    final d = Directory(rel);
    if (d.existsSync()) {
      fontsDir = d;
      break;
    }
  }
  if (fontsDir == null) return;
  final loader = FontLoader('Roboto');
  for (final name in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']) {
    final f = File('${fontsDir.path}$sep$name');
    if (f.existsSync()) {
      final bytes = await f.readAsBytes();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
  }
  await loader.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(_loadBundledFonts);

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> pumpEditor(
    WidgetTester tester,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    bool dark = false,
    double width = 320,
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const RulesEditorScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // #1221: Save is offered only for a changed form, so every row here starts from one edit.
    await dirtyRulesDraft(tester);
  }

  testWidgets('offline save keeps edits intact, shows saveFailed inline banner above 52dp Save, and Retry succeeds', (tester) async {
    var putAttempts = 0;
    final payload = ruleSetPayload('child-1');
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => payload,
      'PATCH /v1/rules/child-1': (_) {
        putAttempts++;
        if (putAttempts == 1) return const FakeNetworkError();
        return {'ok': true};
      },
    });

    await pumpEditor(tester, api, width: 320, textScale: 2.0);
    final l10n = lookupAppLocalizations(const Locale('en'));

    // Edit the daily limit slider so we prove edits stay on screen after failed save.
    final sliderFinder = find.byType(Slider).first;
    await tester.drag(sliderFinder, const Offset(40, 0));
    await tester.pumpAndSettle();
    final editedText = tester.widget<Text>(find.textContaining('Daily limit:').first).data!;

    final saveBtn = find.byKey(const ValueKey('rules-save-button'));
    expect(tester.getRect(saveBtn).height, greaterThanOrEqualTo(52.0));

    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    // No full-page error: edited limit and sliders stay visible on screen.
    expect(find.text(editedText), findsOneWidget);
    expect(find.byType(Slider), findsWidgets);

    // Inline banner sits directly ABOVE the Save button with Retry action and offline copy.
    final banner = find.byKey(const ValueKey('rules-save-error-banner'));
    expect(banner, findsOneWidget);
    expect(find.text(l10n.saveFailed), findsOneWidget);
    expect(tester.getRect(banner).bottom, lessThanOrEqualTo(tester.getRect(saveBtn).top));
    expect(find.byKey(const ValueKey('rules-save-retry')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('rules-save-retry')));
    await tester.tap(find.byKey(const ValueKey('rules-save-retry')));
    await tester.pumpAndSettle();
    expect(putAttempts, 2);
    expect(banner, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('server refusal uses saveFailedServer without connection copy or raw status/request ids, and preserves Save width while saving', (tester) async {
    final gate = Completer<Map<String, dynamic>>();
    var call = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'PATCH /v1/rules/child-1': (_) {
        call++;
        if (call == 1) {
          return const FakeHttpError(503, {'error': 'internal_db_timeout', 'requestId': 'req-998877'});
        }
        return FakeDeferred(gate.future);
      },
    });

    await pumpEditor(tester, api, width: 320, textScale: 2.0);
    final l10n = lookupAppLocalizations(const Locale('en'));

    final saveBtn = find.byKey(const ValueKey('rules-save-button'));
    final idleSize = tester.getSize(saveBtn);
    expect(idleSize.height, greaterThanOrEqualTo(52.0));

    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(find.text(l10n.saveFailedServer), findsOneWidget);
    expect(find.text(l10n.saveFailed), findsNothing);
    expect(find.textContaining('503'), findsNothing);
    expect(find.textContaining('req-998877'), findsNothing);
    expect(find.textContaining('internal_db_timeout'), findsNothing);

    // Retry and keep mid-flight spinner on screen to verify Save button keeps width & height.
    await tester.ensureVisible(find.byKey(const ValueKey('rules-save-retry')));
    await tester.tap(find.byKey(const ValueKey('rules-save-retry')));
    await tester.pump();
    final savingSize = tester.getSize(saveBtn);
    expect(savingSize.width, closeTo(idleSize.width, 0.1));
    expect(savingSize.height, greaterThanOrEqualTo(52.0));
    expect(find.descendant(of: saveBtn, matching: find.byType(CircularProgressIndicator)), findsOneWidget);

    gate.complete({'ok': true});
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    for (final offline in [true, false]) {
      testWidgets('Arabic save error banner renders at 320px/200% with uncut Save button (dark=$dark, offline=$offline)', (tester) async {
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
          'PATCH /v1/rules/child-1': (_) => offline ? const FakeNetworkError() : const FakeHttpError(500),
        });

        await pumpEditor(tester, api, locale: const Locale('ar'), dark: dark, width: 320, textScale: 2.0);
        final l10n = lookupAppLocalizations(const Locale('ar'));
        final saveBtn = find.byKey(const ValueKey('rules-save-button'));
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(find.text(offline ? l10n.saveFailed : l10n.saveFailedServer), findsOneWidget);
        final retryFinder = find.byKey(const ValueKey('rules-save-retry'));
        expect(retryFinder, findsOneWidget);
        final saveRect = tester.getRect(saveBtn);
        expect(saveRect.height, greaterThanOrEqualTo(52.0));
        expect(saveRect.bottom, lessThanOrEqualTo(720.0));
        expect(tester.getRect(retryFinder).bottom, lessThanOrEqualTo(saveRect.top));
        expect(tester.takeException(), isNull);
      });
    }
  }

  // #801: the API refuses a bedtime that overlaps school hours with a typed body. The parent must read the
  // Bureaus' sentence with the days that are actually shared — never the body, never a hint at allowOverlap.
  // Two-day, five-day and seven-day cases are the ones the Bureaus said they would review (#801, #604).
  const arSentence =
      // Arabic Bureau 6 Dec 03:03 UAE (#1519 comment 7447253174): shorter, so the banner fits at 320 px / 200%.
      '\u064a\u062a\u062f\u0627\u062e\u0644 \u0645\u0639 \u0627\u0644\u0645\u062f\u0631\u0633\u0629: {days}. \u063a\u064a\u0651\u0631 \u0623\u062d\u062f\u0647\u0645\u0627.';
  for (final c in [
    (
      locale: const Locale('en'),
      days: [1, 2],
      expected: 'This overlaps with School hours on Mon, Tue. Change one of them.',
      label: 'English two-day list',
    ),
    (
      locale: const Locale('en'),
      days: [1, 2, 3, 4, 5],
      expected: 'This overlaps with School hours on Mon, Tue, Wed, Thu, Fri. Change one of them.',
      label: 'English five-day list',
    ),
    (
      locale: const Locale('ar'),
      days: [1, 2],
      expected: arSentence.replaceFirst('{days}', '\u0627\u0644\u0627\u062b\u0646\u064a\u0646 \u0648\u0627\u0644\u062b\u0644\u0627\u062b\u0627\u0621'),
      label: 'Arabic two-day list joined with waw and no comma',
    ),
    (
      locale: const Locale('ar'),
      days: [1, 2, 3, 4, 5],
      expected: arSentence.replaceFirst('{days}', '\u0627\u0644\u0627\u062b\u0646\u064a\u0646 \u0648\u0627\u0644\u062b\u0644\u0627\u062b\u0627\u0621 \u0648\u0627\u0644\u0623\u0631\u0628\u0639\u0627\u0621 \u0648\u0627\u0644\u062e\u0645\u064a\u0633 \u0648\u0627\u0644\u062c\u0645\u0639\u0629'),
      label: 'Arabic five-day list joined with waw and no commas',
    ),
  ]) {
    testWidgets('#801 schedule overlap shows the Bureaus sentence (${c.label})', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
        'PATCH /v1/rules/child-1': (_) => FakeHttpError(400, {
              'error': 'schedule_overlap',
              'windows': {
                'bedtime': {'start': '21:00', 'end': '07:00'},
                'schoolHours': {'start': '07:00', 'end': '14:00', 'days': c.days},
              },
            }),
      });

      await pumpEditor(tester, api, locale: c.locale, width: 320);
      await tester.tap(find.byKey(const ValueKey('rules-save-button')));
      await tester.pumpAndSettle();

      expect(find.text(c.expected), findsOneWidget);
      // The body's own words must never reach a parent, and neither must the override hint.
      expect(find.textContaining('allowOverlap'), findsNothing);
      expect(find.textContaining('schedule_overlap'), findsNothing);
      expect(find.textContaining('overlaps school hours'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets('#801 seven shared days read as one phrase (${locale.languageCode})', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
        'PATCH /v1/rules/child-1': (_) => FakeHttpError(400, {
              'error': 'schedule_overlap',
              'windows': {
                'bedtime': {'start': '21:00', 'end': '07:00'},
                'schoolHours': {'start': '07:00', 'end': '14:00', 'days': [1, 2, 3, 4, 5, 6, 7]},
              },
            }),
      });
      await pumpEditor(tester, api, locale: locale, width: 320);
      final l10n = lookupAppLocalizations(locale);
      await tester.tap(find.byKey(const ValueKey('rules-save-button')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.scheduleOverlapSchool(l10n.weekdayAllDays)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

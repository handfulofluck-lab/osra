import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1372: a parent corrects a child's birth year on the child's page. The server decides whether it is allowed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const route = 'PATCH /v1/family/children/child-1';
  const open = ValueKey('editBirthYear');
  const field = ValueKey('editBirthYearField');
  const save = ValueKey('editBirthYearSave');
  final en = lookupAppLocalizations(const Locale('en'));

  Future<FakeApiClient> pump(WidgetTester tester,
      {Object? answer, Map<String, dynamic>? me, Locale locale = const Locale('en'), double textScale = 1, bool dark = false}) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: me),
      route: (_) => answer ?? {'id': 'child-1'},
    });
    tester.view.physicalSize = Size(textScale == 1 ? 400 : 320, textScale == 1 ? 1600 : 1400);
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
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: const ChildDetailScreen(childId: 'child-1'),
      ),
    ));
    await settle(tester);
    return api;
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.byKey(open), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(open));
    await settle(tester);
  }

  testWidgets('a corrected year is sent and the family is read again', (tester) async {
    final api = await pump(tester);
    await openSheet(tester);
    final reads = api.calls('GET', '/v1/family/me').length;
    await tester.enterText(find.byKey(field), '2012');
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(api.calls('PATCH', '/v1/family/children/child-1').single.data, {'birthYear': 2012});
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(reads));
    expect(find.byKey(field), findsNothing);
  });

  testWidgets('a year out of range, or the same year, sends nothing', (tester) async {
    final api = await pump(tester);
    await openSheet(tester);
    await tester.enterText(find.byKey(field), '2008');
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(find.text(en.p04BirthYearRange('\u{2066}2009\u{2069}', '\u{2066}2025\u{2069}')), findsOneWidget);
    await tester.enterText(find.byKey(field), '2013');
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(find.byKey(field), findsNothing);
    expect(api.calls('PATCH', '/v1/family/children/child-1'), isEmpty);
  });

  // Mutant: drop the `childNotAvailableText` branch and the 428 row shows the plain failure.
  for (final (status, code) in [(403, 'birth_year_locked'), (428, 'not_yet_available'), (428, 'monitoring_ended')]) {
    testWidgets('$code keeps the sheet open with one neutral sentence', (tester) async {
      await pump(tester, answer: FakeHttpError(status, {'error': code}));
      await openSheet(tester);
      await tester.enterText(find.byKey(field), '2010');
      await tester.tap(find.byKey(save));
      await settle(tester);
      expect(find.text(en.editBirthYearLocked('\u{2066}support@osratech.com\u{2069}')), findsOneWidget);
      expect(find.byKey(field), findsOneWidget);
      final refusal = find.byKey(const ValueKey('editBirthYearRefusal'));
      expect(find.ancestor(of: refusal, matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true)), findsOneWidget);
    });
  }

  testWidgets('a co-parent without the rules permission has no edit button', (tester) async {
    final me = familyMeTwoChildren();
    me['parent'] = {...me['parent'] as Map<String, dynamic>, 'role': 'guardian', 'permissions': ['alerts']};
    await pump(tester, me: me);
    expect(find.text(en.bornYear(2013), skipOffstage: false), findsOneWidget);
    expect(find.byKey(open, skipOffstage: false), findsNothing);
  });

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final (refused, dark) in [(false, false), (true, false), (true, true)]) {
      final name = '${refused ? 'refused' : 'open'}${dark ? '-dark' : ''}-${locale.languageCode}';
      testWidgets('frame $name 320 px 200%', (tester) async {
        await pump(tester,
            answer: const FakeHttpError(403, {'error': 'birth_year_locked'}), locale: locale, textScale: 2, dark: dark);
        await openSheet(tester);
        if (refused) {
          await tester.enterText(find.byKey(field), '2010');
          FocusManager.instance.primaryFocus?.unfocus();
          await settle(tester);
          await tester.ensureVisible(find.byKey(save));
          await tester.tap(find.byKey(save));
          await settle(tester);
        }
        expect(find.byKey(field), findsOneWidget);
        if (refused) {
          // The address stays on one line, so a parent can read and copy it.
          final text = tester.state<EditableTextState>(find.descendant(
              of: find.byKey(const ValueKey('editBirthYearRefusal')), matching: find.byType(EditableText)));
          final start = text.textEditingValue.text.indexOf('support@');
          final boxes = text.renderEditable.getBoxesForSelection(
              TextSelection(baseOffset: start, extentOffset: start + 'support@osratech.com'.length));
          expect(boxes.map((b) => b.top.round()).toSet(), hasLength(1));
        }
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(
            tester, '1372-edit-year-$name-320-200.png');
      });
    }
  }
}

/// The page holds a live socket and timers, so `pumpAndSettle` may never return.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

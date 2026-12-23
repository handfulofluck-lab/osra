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

import 'birth_date_picker.dart';
import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1372: a parent corrects a child's date of birth on the child's page. The server decides whether it is allowed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const route = 'PATCH /v1/family/children/child-1';
  const open = ValueKey('editBirthDate');
  const field = ValueKey('editBirthDateField');
  const save = ValueKey('editBirthDateSave');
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

  testWidgets('a corrected date is sent and the family is read again', (tester) async {
    final api = await pump(tester);
    await openSheet(tester);
    final reads = api.calls('GET', '/v1/family/me').length;
    await pickBirthDate(tester, field, DateTime(2012, 2, 29));
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(api.calls('PATCH', '/v1/family/children/child-1').single.data, {'birthDate': '2012-02-29'});
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(reads));
    expect(find.byKey(field), findsNothing);
  });

  testWidgets('the same date sends nothing', (tester) async {
    final api = await pump(tester);
    await openSheet(tester);
    await pickBirthDate(tester, field, DateTime(2013, 6, 15));
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(find.byKey(field), findsNothing);
    expect(api.calls('PATCH', '/v1/family/children/child-1'), isEmpty);
  });

  testWidgets('a child stored without a date asks for one and saves nothing until it is chosen', (tester) async {
    final me = familyMeTwoChildren();
    ((me['children'] as List).first as Map).remove('birthDate');
    final api = await pump(tester, me: me);
    expect(find.text(en.birthDateMissing, skipOffstage: false), findsOneWidget);
    await openSheet(tester);
    await tester.tap(find.byKey(save));
    await settle(tester);
    expect(find.text(en.birthDateRequired), findsOneWidget);
    expect(api.calls('PATCH', '/v1/family/children/child-1'), isEmpty);
  });

  // Mutants: drop the `childNotAvailableText` branch and the 428 rows show the plain failure; drop the
  // `birth_date_closes_child` branch and the 409 row does.
  final locked = en.editBirthDateLocked('\u{2066}support@osratech.com\u{2069}');
  for (final (status, code, sentence) in [
    (403, 'birth_date_locked', locked),
    (409, 'birth_date_closes_child', en.editBirthDateWouldEnd),
    (428, 'not_yet_available', locked),
    (428, 'monitoring_ended', locked),
  ]) {
    testWidgets('$code keeps the sheet open with one neutral sentence', (tester) async {
      await pump(tester, answer: FakeHttpError(status, {'error': code}));
      await openSheet(tester);
      await pickBirthDate(tester, field, DateTime(2010, 3, 4));
      await tester.tap(find.byKey(save));
      await settle(tester);
      expect(find.text(sentence), findsOneWidget);
      expect(find.byKey(field), findsOneWidget);
      final refusal = find.byKey(const ValueKey('editBirthDateRefusal'));
      expect(find.ancestor(of: refusal, matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true)), findsOneWidget);
    });
  }

  testWidgets('a co-parent without the rules permission has no edit button', (tester) async {
    final me = familyMeTwoChildren();
    me['parent'] = {...me['parent'] as Map<String, dynamic>, 'role': 'guardian', 'permissions': ['alerts']};
    await pump(tester, me: me);
    expect(find.text(en.bornOn('June 15, 2013'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(open, skipOffstage: false), findsNothing);
  });

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets('frame would-end-${locale.languageCode} 320 px 200%', (tester) async {
      await pump(tester,
          answer: const FakeHttpError(409, {'error': 'birth_date_closes_child'}), locale: locale, textScale: 2);
      await openSheet(tester);
      await pickBirthDate(tester, field, DateTime(2010, 3, 4));
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(tester);
      await tester.ensureVisible(find.byKey(save));
      await tester.tap(find.byKey(save));
      await settle(tester);
      expect(find.text(lookupAppLocalizations(locale).editBirthDateWouldEnd), findsOneWidget);
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, '1372-edit-date-would-end-${locale.languageCode}-320-200.png');
    });
    for (final (refused, dark) in [(false, false), (true, false), (true, true)]) {
      final name = '${refused ? 'refused' : 'open'}${dark ? '-dark' : ''}-${locale.languageCode}';
      testWidgets('frame $name 320 px 200%', (tester) async {
        await pump(tester,
            answer: const FakeHttpError(403, {'error': 'birth_date_locked'}), locale: locale, textScale: 2, dark: dark);
        await openSheet(tester);
        if (refused) {
          await pickBirthDate(tester, field, DateTime(2010, 3, 4));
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
              of: find.byKey(const ValueKey('editBirthDateRefusal')), matching: find.byType(EditableText)));
          final start = text.textEditingValue.text.indexOf('support@');
          final boxes = text.renderEditable.getBoxesForSelection(
              TextSelection(baseOffset: start, extentOffset: start + 'support@osratech.com'.length));
          expect(boxes.map((b) => b.top.round()).toSet(), hasLength(1));
        }
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(
            tester, '1372-edit-date-$name-320-200.png');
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

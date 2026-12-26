import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/computer_zone_question.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1133: the time zone on a child's computer was changed, and a parent says which one its rules follow.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const use = ValueKey('computerZoneUse-dev-1'), keep = ValueKey('computerZoneKeep-dev-1');
  const answerRoute = 'POST /v1/devices/dev-1/time-zone-answer';
  final en = lookupAppLocalizations(const Locale('en'));

  // Windows has one zone for Riyadh and Kuwait: the server shows the family's own city, and asks about the reported one.
  Map<String, dynamic> question(
          {String asked = 'Asia/Riyadh', String now = 'Asia/Kuwait', String follows = 'Asia/Dubai', bool kept = false}) =>
      {'asked': asked, 'now': now, 'follows': follows, if (kept) 'kept': true};

  Map<String, dynamic> me(Map<String, dynamic>? asked, {String role = 'owner', List<String>? permissions}) {
    final base = familyMeTwoChildren(alexPlatform: 'windows', alexModel: 'Home laptop');
    return {
      ...base,
      'parent': {
        ...(base['parent'] as Map).cast<String, dynamic>(),
        'role': role,
        if (permissions != null) 'permissions': permissions,
      },
      'devices': [
        for (final d in (base['devices'] as List).cast<Map<String, dynamic>>())
          d['id'] == 'dev-1' ? {...d, 'status': 'online', if (asked != null) 'timeZoneQuestion': asked} : d,
      ],
    };
  }

  Alert alert({String newZone = 'Asia/Kuwait', String oldZone = 'Asia/Dubai'}) => Alert.fromJson({
        'id': 'a1', 'childId': 'child-1', 'deviceId': 'dev-1', 'severity': 'warning', 'category': 'tamper',
        'title': 'SERVER ENGLISH TITLE', 'body': 'SERVER ENGLISH BODY', 'acknowledged': false,
        'createdAt': '2026-12-26T08:00:00.000Z',
        'metadata': {
          'type': 'computer_zone_changed',
          'bodyKey': 'alertBodyComputerZone',
          'bodyParams': {'newZone': newZone, 'oldZone': oldZone},
        },
      });

  const childPage = ChildDetailScreen(childId: 'child-1');
  Widget alertPage([Alert? shown]) => AlertDetailScreen(
      alertId: 'a1', initialAlert: shown ?? alert(), nowProvider: () => DateTime.utc(2026, 12, 26, 9));

  Future<FakeApiClient> pump(WidgetTester tester, Widget screen, Map<String, dynamic> Function() family,
      {FakeRoute? answer, Locale locale = const Locale('en'), double textScale = 1, bool dark = false}) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family(),
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': <Object>[]},
      answerRoute: answer ?? (_) => {'follows': 'Asia/Riyadh'},
    });
    tester.view.physicalSize = Size(textScale == 1 ? 400 : 320, 2000);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (context, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: screen,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    return api;
  }

  List<Object?> answers(FakeApiClient api) =>
      [for (final r in api.requests) if ('${r.method} ${r.path}' == answerRoute) r.data];

  for (final (name, screen) in [('the page of the child', childPage), ('the alert', alertPage())]) {
    // Mutant: send the zone that is shown instead of the one that was asked about.
    testWidgets('$name: each button answers about the zone the computer reported, and the question goes', (tester) async {
      for (final (button, answer, label) in [
        (use, 'use', en.computerZoneUse(computerZoneName('Asia/Kuwait', 'en'))),
        (keep, 'keep', en.computerZoneKeep(computerZoneName('Asia/Dubai', 'en'))),
      ]) {
        var open = true;
        await tester.pumpWidget(const SizedBox());
        final api = await pump(tester, screen, () => me(open ? question() : null), answer: (_) {
          open = false;
          return {'follows': 'x'};
        });
        expect(find.descendant(of: find.byKey(button), matching: find.text(label)), findsOneWidget);
        await tester.ensureVisible(find.byKey(button));
        await tester.tap(find.byKey(button));
        await tester.pumpAndSettle();
        expect(answers(api), [{'answer': answer, 'zone': 'Asia/Riyadh'}]);
        expect(find.byKey(button), findsNothing);
      }
    });

    testWidgets('$name: no buttons without the right to change the rules, or without a question', (tester) async {
      await pump(tester, screen, () => me(question(), role: 'guardian', permissions: ['alerts']));
      expect(find.byKey(use), findsNothing);
      expect(find.byKey(keep), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, screen, () => me(question(), role: 'guardian', permissions: ['alerts', 'rules']));
      expect(find.byKey(use), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, screen, () => me(null));
      expect(find.byKey(use), findsNothing);
    });

    testWidgets('$name: the computer was changed again meanwhile, so the new question is read', (tester) async {
      var asked = question();
      await pump(tester, screen, () => me(asked), answer: (_) {
        asked = question(asked: 'Europe/London', now: 'Europe/London');
        return FakeHttpError(409, {'error': 'computer_zone_changed'});
      });
      await tester.ensureVisible(find.byKey(use));
      await tester.tap(find.byKey(use));
      await tester.pumpAndSettle();
      expect(find.text(en.computerZoneUse(computerZoneName('Europe/London', 'en'))), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  }

  // Mutants: "Use" first or filled; a narrower button for one of the answers.
  testWidgets('neither answer is pushed: the same look and width, and "Keep" first', (tester) async {
    await pump(tester, childPage, () => me(question()));
    expect(tester.widget(find.byKey(use)), isA<OutlinedButton>());
    expect(tester.widget(find.byKey(keep)), isA<OutlinedButton>());
    expect(tester.getSize(find.byKey(use)), tester.getSize(find.byKey(keep)));
    expect(tester.getTopLeft(find.byKey(keep)).dy, lessThan(tester.getTopLeft(find.byKey(use)).dy));
  });

  // Mutants: a dead end after "Keep"; the line also in the alert, for a parent without the right, or with the coloured box.
  testWidgets('after "Keep" the page of the child has a quiet line with one way to change it', (tester) async {
    const line = ValueKey('computerZoneKept-dev-1'), box = ValueKey('computerZone-dev-1');
    Map<String, dynamic>? asked = question(kept: true);
    final api = await pump(tester, childPage, () => me(asked), answer: (_) {
      asked = null;
      return {'follows': 'Asia/Riyadh'};
    });
    expect(find.text(en.computerZoneKept(computerZoneName('Asia/Kuwait', 'en'), computerZoneName('Asia/Dubai', 'en'))), findsOneWidget);
    expect(find.byKey(line), findsOneWidget);
    expect(find.byKey(box), findsNothing);
    // Mutant: leave the button's own margin, so its words stand further in than the sentence.
    final word = find.descendant(of: find.byKey(use), matching: find.byType(Text));
    expect(tester.getTopLeft(word).dx, tester.getTopLeft(find.byKey(line)).dx);
    expect(tester.getSize(find.byKey(use)).height, greaterThanOrEqualTo(48));
    expect(find.byKey(keep), findsNothing);
    await tester.ensureVisible(find.byKey(use));
    await tester.tap(find.byKey(use));
    await tester.pumpAndSettle();
    expect(answers(api), [{'answer': 'use', 'zone': 'Asia/Riyadh'}]);
    expect(find.byKey(line), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, childPage, () => me(question(kept: true), role: 'guardian', permissions: ['alerts']));
    expect(find.byKey(line), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, alertPage(), () => me(question(kept: true)));
    expect(find.byKey(line), findsNothing);
    expect(find.byKey(use), findsNothing);
  });

  testWidgets('no connection: the question stays, and the app says so', (tester) async {
    await pump(tester, childPage, () => me(question()), answer: (_) => FakeHttpError(500, {'error': 'x'}));
    await tester.ensureVisible(find.byKey(use));
    await tester.tap(find.byKey(use));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(use), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('an older alert keeps its own sentence, and the question below it is the current one', (tester) async {
    String said(String now) => en.alertBodyComputerZone(computerZoneName(now, 'en'), computerZoneName('Asia/Dubai', 'en'));
    await pump(tester, alertPage(alert(newZone: 'Asia/Tokyo')), () => me(question()));
    expect(find.text(said('Asia/Tokyo')), findsOneWidget);
    expect(find.text(said('Asia/Kuwait')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, alertPage(), () => me(question()));
    expect(find.text(said('Asia/Kuwait')), findsOneWidget, reason: 'not twice');
  });

  test('a fixed offset is shown with the sign that people use', () {
    expect(computerZoneName('Etc/GMT+11', 'en'), contains('GMT-11'));
    expect(computerZoneName('Etc/GMT-3', 'ar'), contains('GMT+3'));
    expect(computerZoneName('Asia/Dubai', 'en'), contains('Dubai (GMT+4)'));
  });

  // Mutants: drop the minutes; write the offset twice for a zone of the app's own list; show "GMT+0" when the server sent none.
  testWidgets('a zone outside the list of the app has its offset too, in the question and in the alert', (tester) async {
    expect(computerZoneName('Asia/Ho_Chi_Minh', 'en', 420), contains('Ho Chi Minh (GMT+7)'));
    expect(computerZoneName('Asia/Kathmandu', 'ar', 345), contains('Kathmandu (GMT+5:45)'));
    expect(computerZoneName('Asia/Dubai', 'en', 240), computerZoneName('Asia/Dubai', 'en'));
    expect(computerZoneName('Asia/Kathmandu', 'en'), isNot(contains('GMT')));

    final asked = {...question(asked: 'Asia/Kathmandu', now: 'Asia/Kathmandu', follows: 'Asia/Ho_Chi_Minh'), 'nowOffset': 345, 'followsOffset': 420};
    await pump(tester, childPage, () => me(asked));
    expect(find.descendant(of: find.byKey(use), matching: find.textContaining('Kathmandu (GMT+5:45)')), findsOneWidget);
    expect(find.descendant(of: find.byKey(keep), matching: find.textContaining('Ho Chi Minh (GMT+7)')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    final json = Alert.fromJson({
      'id': 'a1', 'childId': 'child-1', 'deviceId': 'dev-1', 'severity': 'warning', 'category': 'tamper',
      'title': 'SERVER ENGLISH TITLE', 'body': 'SERVER ENGLISH BODY', 'acknowledged': false,
      'createdAt': '2026-12-26T08:00:00.000Z',
      'metadata': {
        'type': 'computer_zone_changed',
        'bodyKey': 'alertBodyComputerZone',
        'bodyParams': {'newZone': 'Asia/Kathmandu', 'oldZone': 'Asia/Ho_Chi_Minh', 'newOffset': 345, 'oldOffset': 420},
      },
    });
    await pump(tester, alertPage(json), () => me(null));
    expect(find.text(en.alertBodyComputerZone(computerZoneName('Asia/Kathmandu', 'en', 345), computerZoneName('Asia/Ho_Chi_Minh', 'en', 420))), findsOneWidget);
  });

  test('renaming the computer keeps the question, and a broken one is none', () {
    expect(Device.fromJson({'id': 'd', 'timeZoneQuestion': question()}).withDisplayName('x').timeZoneQuestion?.asked, 'Asia/Riyadh');
    for (final broken in [null, 'x', <String, dynamic>{}, {'asked': 'Asia/Riyadh', 'now': 'Asia/Kuwait'}]) {
      expect(Device.fromJson({'id': 'd', 'timeZoneQuestion': broken}).timeZoneQuestion, isNull);
    }
  });

  // The pictures for the Bureaus, and no text cut or overflowing at the largest size.
  for (final locale in AppLocalizations.supportedLocales) {
    for (final (size, dark) in [(1.0, false), (1.0, true), (2.0, false), (2.0, true)]) {
      final shown = locale.languageCode == 'en' || locale.languageCode == 'ar';
      if (!shown && (size == 1 || dark)) continue;
      for (final (page, screen) in [('alert', alertPage()), ('child', childPage)]) {
        final name = '$page-$locale-${size == 1 ? 'normal' : 'largest'}${dark ? '-dark' : ''}';
        testWidgets('frame $name', (tester) async {
          await pump(tester, screen, () => me(question()), locale: locale, textScale: size, dark: dark);
          expect(find.byKey(use), findsOneWidget);
          expect(find.byKey(keep), findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, '1133-zone-$name.png');
        });
      }
    }
  }
}

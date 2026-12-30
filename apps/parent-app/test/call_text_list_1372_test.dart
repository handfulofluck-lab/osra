// #1372, OSRA Kids Full: the question about calls and texts in setup, its place in the child's Overview, and the row
// "Text messages" in Social monitoring and in the setup step.
//
// Mutants:
// - A choice set beforehand (`_showCallTextList = false`), or an answer sent without one -> "nothing is chosen" fails.
// - Leave out the edition or the server's word in `showsCallTextList` / `showsTextMessages` -> "only where" fails.
// - Leave `expectedRulesVersion` out of `saveCallTextList` -> the saved bodies differ.
// - `monitoring[kTextMessagesKey] ?? true` -> "a missing value is off, as on the phone" fails.
// - Leave out `unreadableSwitches` -> "never shown as off" fails.
// - Leave out `mayChangeRules` -> the parent without the right can switch.
// - Leave out `unsaved.show()` in the sheet, or between the two saves of the setup step -> "was left" fails.
import 'dart:async';

import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/social/call_text_list.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true}));

  /// A server that keeps what it is sent, and refuses a save that doesn't name the current rules.
  late Map<String, dynamic> stored;
  late int version;

  Future<FakeApiClient> pump(
    WidgetTester tester,
    Widget screen, {
    String flavour = 'full',
    bool list = true,
    bool check = true,
    Map<String, dynamic> social = const {'whatsapp': true, 'sms': true},
    List<String>? guardianWith,
    int refusals = 0,
    Object? putAnswer,
    Future<void>? holdPatch,
    String? smsState,
    Locale locale = const Locale('en'),
    double? narrowAtScale,
  }) async {
    tester.view.physicalSize = narrowAtScale == null ? const Size(1000, 3200) : const Size(320, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (narrowAtScale != null) {
      tester.platformDispatcher.textScaleFactorTestValue = narrowAtScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    stored = {...social};
    version = 5;
    var refuse = refusals;
    Map<String, dynamic> rules() => {
          ...ruleSetPayload('child-1'),
          'rulesVersion': version,
          'socialMonitoringOrigin': 'submitted',
          'socialMonitoring': {...stored},
          'textFeatures': {'callTextList': list, 'textCheck': check},
        };
    Object? save(RecordedRequest req, {required bool put}) {
      if (put && putAnswer != null) return putAnswer;
      final body = Map<String, dynamic>.from(req.data as Map);
      if (put && refuse > 0) {
        refuse--;
        version++;
        return const FakeHttpError(409);
      }
      if (body['expectedRulesVersion'] != version) return const FakeHttpError(409);
      final map = Map<String, dynamic>.from(body['socialMonitoring'] as Map);
      stored = put ? map : {...stored, ...map};
      version++;
      return rules();
    }

    final routes = standardRoutes();
    final family = Map<String, dynamic>.from(await Future.value(routes['GET /v1/family/me']!(
        RecordedRequest(method: 'GET', path: '/v1/family/me'))) as Map);
    final devices = [for (final d in family['devices'] as List) Map<String, dynamic>.from(d as Map)];
    devices.first.addAll({
      'platform': 'android',
      'clientFlavour': flavour,
      if (smsState != null) 'setup': {'features': {'call_sms_log': smsState}},
    });
    final parent = Map<String, dynamic>.from(family['parent'] as Map);
    if (guardianWith != null) parent.addAll({'role': 'guardian', 'permissions': guardianWith});
    final api = FakeApiClient({
      ...routes,
      'GET /v1/family/me': (_) => {...family, 'devices': devices, 'parent': parent},
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(apps: [installedAppJson('com.whatsapp', 'WhatsApp')]),
      'GET /v1/rules/child-1': (_) => rules(),
      'PATCH /v1/rules/child-1': (req) => holdPatch == null
          ? save(req, put: false)
          : FakeDeferred(holdPatch.then((_) => save(req, put: false))),
      'PUT /v1/rules/child-1': (req) => save(req, put: true),
    });
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: AppTheme.light,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    ));
    // The card on the Overview draws nothing until its two answers are there, so nothing else keeps the test waiting.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '$locale ${screen.runtimeType}');
    return api;
  }

  const setup = SetupMonitoringScreen(childId: 'child-1');
  const overview = Scaffold(body: SingleChildScrollView(child: CallTextListCard(childId: 'child-1')));
  const social = Scaffold(body: SingleChildScrollView(child: MonitoringTogglesSection(childId: 'child-1')));

  Finder key(String name) => find.byKey(ValueKey(name));
  Future<void> tap(WidgetTester tester, String name) async {
    await tester.ensureVisible(key(name));
    await tester.tap(key(name));
    await tester.pumpAndSettle();
  }

  bool? chosen(WidgetTester tester) => tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>)).groupValue;
  Map<String, dynamic> sent(FakeApiClient api, String method) =>
      Map<String, dynamic>.from(api.requests.lastWhere((r) => r.method == method).data as Map);

  group('setup', () {
    testWidgets('nothing is chosen beforehand, and going on without an answer sends none', (tester) async {
      final api = await pump(tester, setup);
      expect(find.text('Show phone calls and texts?'), findsOneWidget);
      expect(chosen(tester), isNull);
      await tap(tester, 'setupMonitoringContinue');
      expect(api.requests.where((r) => r.method == 'PUT'), isEmpty);
      expect((sent(api, 'PATCH')['socialMonitoring'] as Map).keys, isNot(contains('sms')));
      expect(stored, isNot(contains(kCallTextListKey)));
    });

    for (final (answer, show) in [('callTextListShow', true), ('callTextListDontShow', false)]) {
      testWidgets('$answer is saved with the current version of the rules', (tester) async {
        final api = await pump(tester, setup);
        await tap(tester, answer);
        await tap(tester, 'setupMonitoringContinue');
        expect(stored[kCallTextListKey], show);
        expect(stored['sms'], isTrue);
        expect(sent(api, 'PUT')['expectedRulesVersion'], 6);
      });
    }

    testWidgets('another parent saves in between: read again, and saved', (tester) async {
      await pump(tester, setup, refusals: 1);
      await tap(tester, 'callTextListShow');
      await tap(tester, 'setupMonitoringContinue');
      expect(stored[kCallTextListKey], isTrue);
    });

    testWidgets('an answer that could not be saved says so, and the step stays', (tester) async {
      await pump(tester, setup, putAnswer: const FakeHttpError(500));
      await tap(tester, 'callTextListShow');
      await tap(tester, 'setupMonitoringContinue');
      expect(find.byType(SnackBar), findsOneWidget);
      expect(chosen(tester), isTrue);
      expect(tester.widget<FilledButton>(key('setupMonitoringContinue')).onPressed, isNotNull);
    });

    testWidgets('an answer that was not sent because the step was left says so', (tester) async {
      final patch = Completer<void>();
      final api = await pump(tester, const _Leaves(setup), holdPatch: patch.future);
      await tap(tester, 'callTextListShow');
      await tester.ensureVisible(key('setupMonitoringContinue'));
      await tester.tap(key('setupMonitoringContinue'));
      await tester.pump();
      tester.state<_LeavesState>(find.byType(_Leaves)).leave();
      await tester.pump();
      patch.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(api.requests.where((r) => r.method == 'PUT'), isEmpty);
      expect(key('unsavedChildNotice'), findsOneWidget);
    });

    testWidgets('"Text messages" is the first row, as the server has it, and saved when touched', (tester) async {
      final api = await pump(tester, setup, social: {'whatsapp': true, 'sms': false});
      expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile).first).key, const ValueKey('setupMonitoring_sms'));
      expect(tester.widget<CheckboxListTile>(key('setupMonitoring_sms')).value, isFalse);
      await tap(tester, 'setupMonitoring_sms');
      await tap(tester, 'setupMonitoringContinue');
      expect((sent(api, 'PATCH')['socialMonitoring'] as Map)['sms'], isTrue);
    });
  });

  group('only where it exists:', () {
    for (final (name, flavour, list, check, question, row) in [
      ('Full, everything open', 'full', true, true, true, true),
      ('Full, Chat Check closed', 'full', true, false, true, false),
      ('Full, no list in this country', 'full', false, true, false, true),
      ('the store edition', 'play', true, true, false, false),
    ]) {
      testWidgets(name, (tester) async {
        await pump(tester, setup, flavour: flavour, list: list, check: check);
        expect(key('callTextListShow'), question ? findsOneWidget : findsNothing);
        expect(key('callTextListCheckNote'), question && check ? findsOneWidget : findsNothing);
        expect(key('setupMonitoring_sms'), row ? findsOneWidget : findsNothing);
        await pump(tester, overview, flavour: flavour, list: list, check: check);
        expect(key('callTextListTile'), question ? findsOneWidget : findsNothing);
        await pump(tester, social, flavour: flavour, list: list, check: check);
        expect(key('socialAppRow-sms'), row ? findsOneWidget : findsNothing);
      });
    }
  });

  group('Overview', () {
    Finder value(String text) => find.descendant(of: key('callTextListTile'), matching: find.text(text));

    testWidgets('off without an answer, on after a yes, and off again says what happens', (tester) async {
      final api = await pump(tester, overview);
      expect(value('Off'), findsOneWidget);
      await tap(tester, 'callTextListTile');
      expect(chosen(tester), isNull);
      expect(tester.widget<FilledButton>(key('callTextListSave')).onPressed, isNull);
      await tap(tester, 'callTextListShow');
      expect(key('callTextListOffNote'), findsNothing);
      await tap(tester, 'callTextListSave');
      expect(stored, {'whatsapp': true, 'sms': true, kCallTextListKey: true});
      expect(sent(api, 'PUT')['expectedRulesVersion'], 5);
      expect(value('On'), findsOneWidget);

      await tap(tester, 'callTextListTile');
      await tap(tester, 'callTextListDontShow');
      expect(key('callTextListOffNote'), findsOneWidget);
      await tap(tester, 'callTextListSave');
      expect(stored[kCallTextListKey], isFalse);
      expect(value('Off'), findsOneWidget);
    });

    testWidgets('a save that fails says so in the sheet and changes nothing', (tester) async {
      await pump(tester, overview, putAnswer: const FakeHttpError(500));
      await tap(tester, 'callTextListTile');
      await tap(tester, 'callTextListShow');
      await tap(tester, 'callTextListSave');
      expect(key('callTextListError'), findsOneWidget);
      expect(stored, isNot(contains(kCallTextListKey)));
      expect(tester.widget<FilledButton>(key('callTextListSave')).onPressed, isNotNull);
    });

    testWidgets('a save that fails after the sheet was left says so', (tester) async {
      final answer = Completer<Object?>();
      await pump(tester, overview, putAnswer: FakeDeferred(answer.future));
      await tap(tester, 'callTextListTile');
      await tap(tester, 'callTextListShow');
      await tester.tap(key('callTextListSave'));
      await tester.pump();
      Navigator.of(tester.element(key('callTextListSave'))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(key('callTextListSave'), findsNothing);
      answer.complete(const FakeHttpError(500));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(key('unsavedChildNotice'), findsOneWidget);
    });

    testWidgets('an unreadable value is never shown as off', (tester) async {
      await pump(tester, overview, social: {'whatsapp': true, kCallTextListKey: 'broken'});
      expect(value('Off'), findsNothing);
      expect(value('Unknown'), findsOneWidget);
    });

    testWidgets('a parent who may not change the rules sees it and cannot switch it', (tester) async {
      await pump(tester, overview, guardianWith: ['alerts'], social: {kCallTextListKey: true});
      expect(value('On'), findsOneWidget);
      expect(tester.widget<ListTile>(key('callTextListTile')).onTap, isNull);
    });
  });

  group('Social monitoring', () {
    String state(WidgetTester tester) => tester.widget<Text>(key('socialAppState-sms')).data!;
    SwitchListTile row(WidgetTester tester) => tester.widget<SwitchListTile>(key('socialAppRow-sms'));

    testWidgets('"Text messages" stands above the apps and is saved', (tester) async {
      await pump(tester, social);
      expect(tester.getTopLeft(key('socialAppRow-sms')).dy, lessThan(tester.getTopLeft(key('socialAppRow-whatsapp')).dy));
      expect(state(tester), 'Checking');
      await tap(tester, 'socialAppRow-sms');
      expect(state(tester), 'Off');
      await tap(tester, 'socialSaveMonitoring');
      expect(stored['sms'], isFalse);
      expect(stored, isNot(contains(kCallTextListKey)));
    });

    testWidgets('saving another app keeps both answers', (tester) async {
      await pump(tester, social, social: {'whatsapp': true, 'sms': false, kCallTextListKey: true});
      await tap(tester, 'socialAppRow-whatsapp');
      await tap(tester, 'socialSaveMonitoring');
      expect((stored['whatsapp'], stored['sms'], stored[kCallTextListKey]), (false, false, true));
    });

    testWidgets('a missing value is off, as on the phone', (tester) async {
      await pump(tester, social, social: {'whatsapp': true});
      expect(state(tester), 'Off');
    });

    testWidgets('a phone that cannot read texts is not "Checking"', (tester) async {
      await pump(tester, social, smsState: 'unavailable');
      expect(state(tester), isNot('Checking'));
      expect(row(tester).value, isTrue);
    });

    testWidgets('an unreadable value is never shown as off', (tester) async {
      await pump(tester, social, social: {'whatsapp': true, 'sms': 'broken'});
      expect(state(tester), 'Unknown');
    });

    testWidgets('"Off" for an unreadable value is a choice, and saved', (tester) async {
      await pump(tester, social, social: {'whatsapp': true, 'sms': 'broken'});
      await tap(tester, 'socialAppRow-sms');
      await tap(tester, 'socialAppRow-sms');
      expect(state(tester), 'Off');
      await tap(tester, 'socialSaveMonitoring');
      expect(stored['sms'], isFalse);
      expect(state(tester), 'Off');
    });

    testWidgets('a parent who may not change the rules cannot switch it', (tester) async {
      await pump(tester, social, guardianWith: ['alerts']);
      expect(row(tester).onChanged, isNull);
      await pump(tester, social, guardianWith: ['rules']);
      expect(row(tester).onChanged, isNotNull);
    });
  });

  testWidgets('every language fits at 320 px with 200% text, and names its buttons and rows as they are', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      await pump(tester, setup, locale: locale, narrowAtScale: 2);
      final l10n = AppLocalizations.of(tester.element(key('callTextListShow')));
      for (final name in [l10n.callTextListDontShow, l10n.socialTextMessages, l10n.socialMonitoringTitle]) {
        expect(l10n.callTextListCheckNote, contains(name), reason: '$locale');
      }
      await pump(tester, overview, locale: locale, narrowAtScale: 2, social: {kCallTextListKey: true});
      await tap(tester, 'callTextListTile');
      await tap(tester, 'callTextListDontShow');
      expect(tester.takeException(), isNull, reason: '$locale, the sheet');
      await pump(tester, social, locale: locale, narrowAtScale: 2);
    }
  });
}

/// Shows [child] until the parent leaves it.
class _Leaves extends StatefulWidget {
  final Widget child;
  const _Leaves(this.child);
  @override
  State<_Leaves> createState() => _LeavesState();
}

class _LeavesState extends State<_Leaves> {
  bool _left = false;
  void leave() => setState(() => _left = true);
  @override
  Widget build(BuildContext context) => _left ? const Scaffold(body: SizedBox()) : widget.child;
}

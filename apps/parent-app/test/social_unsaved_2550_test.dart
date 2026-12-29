import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// #2550: a choice on "Social" is never lost without a question, and nothing says "saved" unless the server holds it.
/// The digest preferences had the same fault and keep the same rows.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  Finder key(String value) => find.byKey(ValueKey(value));
  final question = key('rules-discard-dialog');
  final saveApps = key('socialSaveMonitoring');
  final saveContacts = key('socialSaveAllowlist');
  final telegram = key('socialAppRow-telegram');
  const phone = Size(400, 800);

  late Map<String, dynamic> stored;
  late FakeApiClient api;
  late ProviderContainer container;
  late GoRouter router;
  Object? Function(RecordedRequest)? answerSave;
  Object? Function()? answerRead;
  var concerns = 0;

  Object? store(RecordedRequest r) {
    final other = answerSave?.call(r);
    if (other != null) return other;
    return stored = {...stored, ...r.body, 'rulesVersion': (stored['rulesVersion'] as int) + 1};
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
    answerSave = null;
    answerRead = null;
    concerns = 0;
    stored = {...ruleSetPayload('child-1', contactAllowlist: ['111']), 'rulesVersion': 4};
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => answerRead?.call() ?? stored,
      'GET /v1/devices/dev-1/apps': (_) =>
          installedAppsPayload(apps: [installedAppJson('org.telegram.messenger', 'Telegram')]),
      'PUT /v1/rules/child-1': store,
      'PATCH /v1/rules/child-1': store,
      'GET /v1/social/events': (_) => {
            'items': [
              for (var i = 0; i < concerns; i++)
                {
                  'id': 'event-$i',
                  'childId': 'child-1',
                  'deviceId': 'dev-1',
                  'app': 'whatsapp',
                  'sender': 'Sender $i',
                  'text': 'Message $i',
                  'direction': 'received',
                  'severity': 'high',
                  'concerns': ['grooming'],
                  'capturedAt': '2026-12-29T10:00:00.000Z',
                },
            ],
            'total': concerns,
          },
      'GET /v1/digests/prefs': (_) => {
            'dailyEmail': true,
            'weeklyEmail': false,
            'pushEnabled': true,
            'emails': ['qa@osratech.com'],
          },
      'PUT /v1/digests/prefs': (r) => answerSave?.call(r) ?? r.body,
    });
  });

  Future<void> open(WidgetTester tester, String page, {Size size = const Size(1200, 4000), Locale? locale}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      p17SocialEnabledProvider.overrideWithValue(false),
    ]);
    addTearDown(container.dispose);
    router = GoRouter(initialLocation: '/child/child-1/reports', routes: appRoutes);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        locale: locale,
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();
    router.push(page);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  bool on(WidgetTester tester) => tester.widget<SwitchListTile>(telegram).value;
  bool enabled(WidgetTester tester, Finder button) => tester.widget<ButtonStyleButton>(button).onPressed != null;
  int writes() => api.requests.where((r) => r.method != 'GET').length;
  bool pageIs(String page) => router.routerDelegate.currentConfiguration.last.matchedLocation == page;

  Future<void> stay(WidgetTester tester) => tap(tester, key('rules-discard-stay'));
  Future<void> leave(WidgetTester tester) => tap(tester, key('rules-discard-leave'));

  group('the Social page', () {
    const page = '/child/child-1/social';

    for (final (name, back) in <(String, Future<void> Function(WidgetTester))>[
      ('the system Back', (tester) async => tester.binding.handlePopRoute()),
      ('the arrow', (tester) async => tester.tap(find.byType(BackButton))),
    ]) {
      testWidgets('$name asks, "Stay" keeps the choice and "Leave anyway" leaves without a save', (tester) async {
        await open(tester, page);
        await tap(tester, telegram);
        expect(on(tester), isFalse);

        await back(tester);
        await tester.pumpAndSettle();
        expect(question, findsOneWidget);
        expect(find.text(en.mfaCodesLeaveTitle), findsOneWidget);
        await stay(tester);
        expect(pageIs(page), isTrue);
        expect(on(tester), isFalse);

        await back(tester);
        await tester.pumpAndSettle();
        await leave(tester);
        expect(pageIs('/child/child-1/reports'), isTrue);
        expect(writes(), 0);
      });
    }

    testWidgets('leaves without a question when nothing is changed, or when a choice was put back', (tester) async {
      await open(tester, page);
      await tap(tester, telegram);
      await tap(tester, telegram);
      expect(enabled(tester, saveApps), isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(pageIs('/child/child-1/reports'), isTrue);
    });

    testWidgets('leaves without a question after a save, and the choice is stored', (tester) async {
      await open(tester, page);
      await tap(tester, telegram);
      await tap(tester, saveApps);
      expect(find.text(en.monitoringSaved), findsOneWidget);
      expect((stored['socialMonitoring'] as Map)['telegram'], isFalse);
      expect(on(tester), isFalse);
      expect(enabled(tester, saveApps), isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
    });

    testWidgets('Save can be tapped only while there is something to save, for both lists', (tester) async {
      await open(tester, page);
      expect(enabled(tester, saveApps), isFalse);
      expect(enabled(tester, saveContacts), isFalse);

      await tap(tester, telegram);
      expect(enabled(tester, saveApps), isTrue);
      expect(enabled(tester, saveContacts), isFalse);

      tester.widget<InputChip>(find.byType(InputChip)).onDeleted!();
      await tester.pumpAndSettle();
      expect(enabled(tester, saveContacts), isTrue);
    });

    testWidgets('a number still in the field asks before leaving and goes with the save', (tester) async {
      await open(tester, page);
      await tester.enterText(find.byType(TextField), '333');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await stay(tester);
      await tap(tester, saveContacts);
      expect(stored['contactAllowlist'], ['111', '333']);
      expect(find.text(en.allowlistSaved), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    });

    testWidgets('the choice is still there after a failed reload and "Retry"', (tester) async {
      await open(tester, page);
      await tap(tester, telegram);
      answerRead = () => const FakeHttpError(500);
      container.invalidate(rulesProvider('child-1'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50)); // no frame is due until the answer is in
      }
      await tester.pumpAndSettle();
      expect(telegram, findsNothing);
      answerRead = null;
      await tap(tester, find.text(en.retry).first);
      expect(on(tester), isFalse);
      expect(enabled(tester, saveApps), isTrue);
    });

    // Ahmed's rows (osra#2551): with 40 concerns under the apps, scrolling alone lost the choice.
    Future<void> scrollTo(WidgetTester tester, {required bool end}) async {
      final list = tester.state<ScrollableState>(find
          .descendant(of: key('socialSectionsList'), matching: find.byWidgetPredicate((w) => w is Scrollable))
          .first);
      for (var i = 0; i < 3; i++) {
        list.position.jumpTo(end ? list.position.maxScrollExtent : 0);
        await tester.pumpAndSettle();
      }
    }

    testWidgets('scrolling past 40 concerns and back keeps the app off, and Save sends it', (tester) async {
      concerns = 40;
      await open(tester, page, size: phone);
      await tap(tester, telegram);
      final section = tester.state(find.byType(MonitoringTogglesSection));
      await scrollTo(tester, end: true);
      expect(section.mounted, isFalse, reason: 'the row is about a section that is built anew');
      await scrollTo(tester, end: false);
      expect(on(tester), isFalse);
      await tap(tester, saveApps);
      expect((stored['socialMonitoring'] as Map)['telegram'], isFalse);
      expect(find.text(en.monitoringSaved), findsOneWidget);
      expect(saveApps, findsOneWidget, reason: 'the page does not jump away from what was saved');
    });

    testWidgets('scrolling past 40 concerns and back keeps the change to the contacts', (tester) async {
      concerns = 40;
      await open(tester, page, size: phone);
      await scrollTo(tester, end: true);
      tester.widget<InputChip>(find.byType(InputChip)).onDeleted!();
      await tester.enterText(find.byType(TextField), '333');
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus(); // a field with the cursor in it is never taken apart
      await tester.pumpAndSettle();
      final section = tester.state(find.byType(AllowlistSection));
      await scrollTo(tester, end: false);
      expect(section.mounted, isFalse);
      await scrollTo(tester, end: true);
      await tap(tester, saveContacts);
      expect(stored['contactAllowlist'], ['333']);
    });

    testWidgets("a refresh in between keeps the choice and another parent's change", (tester) async {
      await open(tester, page);
      await tap(tester, telegram);
      stored = {
        ...stored,
        'rulesVersion': 5,
        'socialMonitoring': {'whatsapp': false},
      };
      container.invalidate(rulesProvider('child-1'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(on(tester), isFalse);
      await tap(tester, saveApps);
      expect(stored['socialMonitoring'], containsPair('telegram', false));
      expect(stored['socialMonitoring'], containsPair('whatsapp', false));
    });

    for (final (name, change, button, saved) in <(String, Future<void> Function(WidgetTester), Finder, String)>[
      ('apps', (tester) => tap(tester, telegram), saveApps, en.monitoringSaved),
      (
        'contacts',
        (tester) async {
          await tester.enterText(find.byType(TextField), '333');
          await tester.pumpAndSettle();
        },
        saveContacts,
        en.allowlistSaved
      ),
    ]) {
      testWidgets('$name: an answer that holds another value does not say "saved", and Retry sends it again',
          (tester) async {
        await open(tester, page);
        await change(tester);
        answerSave = (_) => stored;
        await tap(tester, button);
        expect(find.text(saved), findsNothing);
        expect(find.text(en.saveFailedServer), findsOneWidget);
        expect(enabled(tester, button), isTrue, reason: 'the choice is kept');

        answerSave = null;
        await tap(tester, find.text(en.retry));
        expect(find.text(saved), findsOneWidget);
        expect(enabled(tester, button), isFalse);
      });
    }

    testWidgets('an answer without the values is checked with a new read', (tester) async {
      await open(tester, page);
      await tap(tester, telegram);
      answerSave = (_) => {'ok': true};
      await tap(tester, saveApps);
      expect(find.text(en.monitoringSaved), findsNothing);
      expect(find.text(en.saveFailedServer), findsOneWidget);
    });

    testWidgets('leaving while a save is on its way does not ask, unless something else is unsaved', (tester) async {
      final answer = Completer<Object?>();
      answerSave = (_) => FakeDeferred(answer.future);
      await open(tester, page);
      await tap(tester, telegram);
      await tap(tester, saveApps);
      await tester.enterText(find.byType(TextField), '333');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await stay(tester);

      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(pageIs('/child/child-1/reports'), isTrue);
      answer.complete(stored);
      await tester.pumpAndSettle();
      expect(key('unsavedChildNotice'), findsOneWidget, reason: 'the server kept the old value');
    });

    testWidgets('a save that fails while its part is scrolled away keeps its Retry', (tester) async {
      final answer = Completer<Object?>();
      concerns = 40;
      await open(tester, page, size: phone);
      await tap(tester, telegram);
      answerSave = (_) => FakeDeferred(answer.future);
      await tap(tester, saveApps);
      await scrollTo(tester, end: true);
      expect(saveApps, findsNothing);
      answer.complete(const FakeHttpError(500));
      await tester.pumpAndSettle();
      expect(key('unsavedChildNotice'), findsNothing);
      expect(find.text(en.retry), findsOneWidget);
    });
  });

  group('the Social tab of the child page', () {
    int tab(WidgetTester tester) => tester.widget<TabBar>(find.byType(TabBar)).controller?.index ??
        DefaultTabController.of(tester.element(find.byType(TabBar))).index;

    Future<void> openTab(WidgetTester tester, {Locale? locale}) async {
      await open(tester, '/child/child-1', locale: locale);
      final l10n = lookupAppLocalizations(locale ?? const Locale('en'));
      await tap(tester, find.widgetWithText(Tab, l10n.tabSocial));
      expect(tab(tester), 2);
      await tap(tester, telegram);
    }

    testWidgets('another tab asks; "Stay" keeps tab and choice, "Leave anyway" goes on', (tester) async {
      await openTab(tester);
      await tap(tester, find.widgetWithText(Tab, en.tabAlerts));
      expect(question, findsOneWidget);
      await stay(tester);
      expect(tab(tester), 2);
      expect(on(tester), isFalse);

      await tap(tester, find.widgetWithText(Tab, en.tabAlerts));
      await leave(tester);
      expect(tab(tester), 4);
      expect(writes(), 0);
      await tap(tester, find.widgetWithText(Tab, en.tabSocial));
      expect(question, findsNothing);
      expect(on(tester), isTrue, reason: 'the choice was dropped on purpose');
    });

    for (final (language, delta, next) in [('en', -500.0, 3), ('en', 500.0, 1), ('ar', 500.0, 3), ('ar', -500.0, 1)]) {
      testWidgets('a swipe by $delta in $language asks and then goes to tab $next', (tester) async {
        await openTab(tester, locale: Locale(language));
        await tester.drag(key('socialSectionsList'), Offset(delta, 0));
        await tester.pumpAndSettle();
        expect(question, findsOneWidget);
        expect(tab(tester), 2);
        await leave(tester);
        expect(tab(tester), next);
      });
    }

    testWidgets('a swipe without unsaved choices just changes the tab', (tester) async {
      await openTab(tester);
      await tap(tester, telegram);
      await tester.drag(key('socialSectionsList'), const Offset(-900, 0));
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(tab(tester), 3);
    });

    testWidgets('Back asks', (tester) async {
      await openTab(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await leave(tester);
      expect(pageIs('/child/child-1/reports'), isTrue);
    });
  });

  group('the digest preferences', () {
    const page = '/settings/digests';
    final weekly = find.widgetWithText(SwitchListTile, en.digestPrefsWeeklyTitle);
    final save = find.ancestor(of: find.text(en.digestPrefsSave), matching: find.bySubtype<ButtonStyleButton>());

    testWidgets('Save waits for a change, Back asks, and a save settles it', (tester) async {
      await open(tester, page);
      expect(enabled(tester, save), isFalse);
      await tap(tester, weekly);
      expect(enabled(tester, save), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await stay(tester);
      expect(tester.widget<SwitchListTile>(weekly).value, isTrue);
      await tap(tester, save);
      expect(find.text(en.digestPrefsSaved), findsOneWidget);
      expect(enabled(tester, save), isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(pageIs('/child/child-1/reports'), isTrue);
    });

    testWidgets('an address still in the field asks too, and "Leave anyway" sends nothing', (tester) async {
      await open(tester, page);
      await tester.enterText(find.byType(TextField), 'aunt@osratech.com');
      await tester.pumpAndSettle();
      expect(enabled(tester, save), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await leave(tester);
      expect(pageIs('/child/child-1/reports'), isTrue);
      expect(writes(), 0);
    });

    testWidgets('an answer that holds another value does not say "saved"', (tester) async {
      await open(tester, page);
      await tap(tester, weekly);
      answerSave = (r) => {...r.body, 'weeklyEmail': false};
      await tap(tester, save);
      expect(find.text(en.digestPrefsSaved), findsNothing);
      expect(find.text(en.saveFailedServer), findsOneWidget);
      expect(enabled(tester, save), isTrue);
    });

    testWidgets('an address that got no mail can be saved again', (tester) async {
      await open(tester, page);
      await tap(tester, weekly);
      answerSave = (r) => {
            ...r.body,
            'recipients': [
              {'email': 'qa@osratech.com', 'status': 'unsent'},
            ],
          };
      await tap(tester, save);
      expect(find.text(en.digestPrefsNotSent), findsOneWidget);
      expect(enabled(tester, save), isTrue);
    });
  });
}

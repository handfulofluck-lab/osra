import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/unsaved_child_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// #1899: a save that fails after the parent moved on says so, names the child and offers the way back.
void main() {
  const first = 'child-1';
  const second = 'child-2';
  const failure = FakeHttpError(500, {'error': 'internal'});
  final notice = find.byKey(const ValueKey('unsavedChildNotice'));

  late Completer<Object?> answer;
  Completer<Object?>? readAnswer;
  late bool internetPaused;
  late FakeApiClient api;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
    readAnswer = null;
    internetPaused = false;
    Object? held(RecordedRequest _) => FakeDeferred(answer.future);
    api = FakeApiClient({
      ...standardRoutes(),
      for (final id in [first, second]) ...{
        'GET /v1/rules/$id': (_) => id == first && readAnswer != null
            ? FakeDeferred(readAnswer!.future)
            : {...ruleSetPayload(id, contactAllowlist: ['111']), 'rulesVersion': 4},
        'GET /v1/controls/children/$id/status': (_) => {'paused': internetPaused},
      },
      'PATCH /v1/rules/$first': held,
      'PATCH /v1/rules/$second': held,
      'PUT /v1/rules/$first': held,
      'POST /v1/controls/children/$first/bonus': held,
      'POST /v1/controls/children/$first/pause': held,
      'POST /v1/controls/children/$first/resume': held,
    });
  });

  Future<void> pump(WidgetTester tester, String page, {bool screenReader = false, String child = first, String? address, bool newHome = true}) async {
    // Made here, not in setUp: an answer has to complete on the test's own clock.
    answer = Completer<Object?>();
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      p07HomeEnabledProvider.overrideWithValue(newHome),
      clockProvider.overrideWithValue(() => DateTime(2026, 11, 26, 10)),
    ]);
    addTearDown(container.dispose);
    router = GoRouter(initialLocation: address ?? '/child/$child/$page', routes: appRoutes, observers: [UndoSnackBarRouteObserver()]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MediaQuery(
        data: MediaQueryData.fromView(tester.view).copyWith(accessibleNavigation: screenReader),
        child: MaterialApp.router(
          scaffoldMessengerKey: appMessengerKey,
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> frames(WidgetTester tester, [int count = 10]) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  final en = lookupAppLocalizations(const Locale('en'));
  final words = en.unsavedChildChange('\u{2068}Alex\u{2069}');

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  Finder key(String value) => find.byKey(ValueKey(value));

  /// Every save on a child's pages, by the page the parent makes it on.
  final saves = <String, (String, Future<void> Function(WidgetTester))>{
    'edit rules': (
      'rules',
      (tester) async {
        await tap(tester, key('bedtimeEnabledSwitch'));
        await tester.pumpAndSettle();
        await tap(tester, key('rules-save-button'));
      }
    ),
    'monitored apps': (
      'social',
      (tester) async {
        await tap(tester, key('socialInAppSearchSwitch'));
        await tester.pumpAndSettle();
        await tap(tester, key('socialSaveMonitoring'));
      }
    ),
    'trusted contacts': (
      'social',
      (tester) async {
        await tester.enterText(find.byType(TextField), '333');
        await tap(tester, find.byTooltip(en.add));
        await tap(tester, find.text(en.saveAllowlist));
      }
    ),
    'a limit': ('screen-time', (tester) => tap(tester, key('screenTimeMore-schoolDays'))),
    'extra time': ('screen-time', (tester) => tap(tester, key('screenTimeAdd15'))),
  };

  int writes() => api.requests.where((r) => r.method != 'GET' && r.path.contains(first)).length;

  for (final MapEntry(key: name, value: (page, save)) in saves.entries) {
    group(name, () {
      for (final (move, address) in [('another child', '/child/$second/$page'), ('another page', '/child/$first/reports')]) {
        testWidgets('a failure after moving to $move names the child, and Open goes back', (tester) async {
          await pump(tester, page);
          await save(tester);
          await frames(tester);
          expect(writes(), 1);
          router.go(address);
          await frames(tester);
          expect(notice, findsNothing);

          answer.complete(failure);
          await frames(tester);
          expect(notice, findsOneWidget);
          expect(find.text(words), findsOneWidget);
          expect(find.descendant(of: find.byType(SnackBar), matching: find.text(en.retry)), findsNothing);

          await tester.tap(find.text(en.unsavedChildChangeOpen));
          await tester.pumpAndSettle();
          expect(router.routerDelegate.currentConfiguration.last.matchedLocation, '/child/$first/$page');
          expect(writes(), 1, reason: 'Open sends nothing');
          expect(router.canPop(), isTrue, reason: 'the page they were on is kept below');
        });
      }

      testWidgets('a save that works after the switch says nothing', (tester) async {
        await pump(tester, page);
        await save(tester);
        await frames(tester);
        router.go('/child/$first/reports');
        await frames(tester);
        answer.complete({
          ...ruleSetPayload(first),
          'rulesVersion': 5,
          ...api.requests.lastWhere((r) => r.method != 'GET').body, // what was sent is what is stored
        });
        await frames(tester);
        expect(notice, findsNothing);
      });

      testWidgets('a failure on the page itself keeps its own words', (tester) async {
        await pump(tester, page);
        await save(tester);
        answer.complete(failure);
        await frames(tester);
        expect(notice, findsNothing);
        expect(find.text(en.retry), findsOneWidget);
      });

      testWidgets('a failure after sign-out says nothing', (tester) async {
        await pump(tester, page);
        await save(tester);
        await frames(tester);
        router.go('/child/$second/$page');
        await frames(tester);
        container.read(sessionScopeControllerProvider).advance();
        answer.complete(failure);
        await frames(tester);
        expect(notice, findsNothing);
      });
    });
  }

  testWidgets('a child chip on Screen time counts as moving on', (tester) async {
    await pump(tester, 'screen-time');
    await saves['a limit']!.$2(tester);
    await frames(tester);
    await tester.tap(find.byType(ChoiceChip).last);
    await frames(tester);
    answer.complete(failure);
    await frames(tester);
    expect(find.text(words), findsOneWidget);
  });

  testWidgets('it names the child the change was for, not the first one', (tester) async {
    await pump(tester, 'rules', child: second);
    await saves['edit rules']!.$2(tester);
    router.go('/child/$first/rules');
    await frames(tester);
    answer.complete(failure);
    await frames(tester);
    expect(find.text(en.unsavedChildChange('\u{2068}Sam\u{2069}')), findsOneWidget);
  });

  testWidgets('a change that was never sent is reported too', (tester) async {
    await pump(tester, 'social');
    readAnswer = Completer<Object?>();
    await saves['monitored apps']!.$2(tester);
    router.go('/child/$second/social');
    await frames(tester);
    readAnswer!.complete({...ruleSetPayload(first), 'rulesVersion': 4});
    await frames(tester);
    expect(writes(), 0);
    expect(find.text(words), findsOneWidget);
  });

  testWidgets('it leaves by itself, so the next notice is not held back', (tester) async {
    await pump(tester, 'rules');
    await saves['edit rules']!.$2(tester);
    router.go('/child/$second/rules');
    await frames(tester);
    answer.complete(failure);
    await frames(tester);
    expect(notice, findsOneWidget);
    await tester.pump(UnsavedChildNotice.duration);
    await frames(tester);
    expect(notice, findsNothing);
  });

  testWidgets('with a screen reader it stays until it is dismissed', (tester) async {
    await pump(tester, 'rules', screenReader: true);
    await saves['edit rules']!.$2(tester);
    router.go('/child/$second/rules');
    await frames(tester);
    answer.complete(failure);
    await frames(tester);
    await tester.pump(UnsavedChildNotice.duration * 3);
    await frames(tester);
    expect(notice, findsOneWidget);
  });

  testWidgets('Open adds no second copy when the parent is back on the page', (tester) async {
    await pump(tester, 'rules');
    await saves['edit rules']!.$2(tester);
    router.go('/child/$second/rules');
    await frames(tester);
    answer.complete(failure);
    await frames(tester);
    router.go('/child/$first/rules');
    await frames(tester);
    await tester.tap(find.text(en.unsavedChildChangeOpen));
    await tester.pumpAndSettle();
    expect(router.canPop(), isFalse);
  });

  testWidgets('without a page the way back is the child\'s Overview, and on it no second copy opens', (tester) async {
    await pump(tester, 'social', child: second);
    final here = tester.element(find.byType(Scaffold).first);
    UnsavedChildNotice.of(here, childId: first).show();
    await frames(tester);
    await tester.tap(find.text(en.unsavedChildChangeOpen));
    await tester.pumpAndSettle();
    String at() => router.routerDelegate.currentConfiguration.last.matchedLocation;
    expect(at(), '/child/$first');
    final depth = router.routerDelegate.currentConfiguration.matches.length;
    UnsavedChildNotice.of(tester.element(find.byType(Scaffold).last), childId: first).show();
    await frames(tester);
    await tester.tap(find.text(en.unsavedChildChangeOpen));
    await tester.pumpAndSettle();
    expect(at(), '/child/$first');
    expect(router.routerDelegate.currentConfiguration.matches.length, depth);
  });

  group('Rest of today, held for Undo', () {
    int sent() => api.calls('POST', '/v1/controls/children/$first/bonus').length;
    final holdLine = find.text(en.stRestOfTodayHold);

    Future<void> holdThenLeave(WidgetTester tester) async {
      await pump(tester, 'screen-time');
      await tap(tester, key('screenTimeRestOfToday'));
      await frames(tester, 5);
      router.go('/child/$first/reports');
      await frames(tester, 5);
      expect(sent(), 0);
    }

    testWidgets('is sent when the parent leaves the page', (tester) async {
      await holdThenLeave(tester);
      await frames(tester, 40);
      expect(sent(), 1);
      expect(api.calls('POST', '/v1/controls/children/$first/bonus').single.body, {'minutes': 1440});
      expect(holdLine, findsNothing, reason: 'Undo goes once it can no longer undo');
      answer.complete({'ok': true});
      await frames(tester);
      expect(notice, findsNothing);
    });

    testWidgets('names the child when that send fails', (tester) async {
      await holdThenLeave(tester);
      await frames(tester, 40);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(words), findsOneWidget);
    });

    testWidgets('Undo still works after leaving', (tester) async {
      await holdThenLeave(tester);
      await frames(tester); // the page change has to end before a tap reaches the bar
      await tester.tap(find.text(en.undo));
      await frames(tester, 60);
      expect(sent(), 0);
    });

    testWidgets('is not sent after a sign-out', (tester) async {
      await holdThenLeave(tester);
      container.read(sessionScopeControllerProvider).advance();
      await frames(tester, 60);
      expect(sent(), 0);
    });

    testWidgets('a second tap after coming back leaves one hold, and Undo stops it', (tester) async {
      await holdThenLeave(tester);
      router.go('/child/$first/screen-time');
      await frames(tester, 5);
      await tap(tester, key('screenTimeRestOfToday'));
      await frames(tester, 5);
      await tester.tap(find.text(en.undo));
      await frames(tester, 60);
      expect(sent(), 0);
    });
  });

  group('extra time from the Home card, held for Undo', () {
    List<int> sent() => [
          for (final r in api.calls('POST', '/v1/controls/children/$first/bonus')) r.body['minutes'] as int,
        ];
    // The first child's card comes first.
    Finder extra(String label) => find.text(label).first;

    Future<void> tapOnHome(WidgetTester tester) async {
      await pump(tester, '', address: '/');
      await tap(tester, extra('+15 min'));
      await frames(tester, 5);
      expect(sent(), isEmpty);
    }

    testWidgets('is sent when Home has gone, and the Undo bar goes with it', (tester) async {
      await tapOnHome(tester);
      router.go('/family');
      await frames(tester, 10);
      expect(find.text(en.undo), findsOneWidget, reason: 'the hold goes on, so its Undo stays');
      expect(sent(), isEmpty);
      await frames(tester, 45);
      expect(sent(), [15]);
      expect(find.text(en.undo), findsNothing);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(words), findsOneWidget);
    });

    testWidgets('Undo on the next page stops it', (tester) async {
      await tapOnHome(tester);
      router.go('/family');
      await frames(tester, 10);
      await tester.tap(find.text(en.undo));
      await frames(tester, 60);
      expect(sent(), isEmpty);
    });

    testWidgets('is not sent after a sign-out', (tester) async {
      await tapOnHome(tester);
      router.go('/family');
      await frames(tester, 10);
      container.read(sessionScopeControllerProvider).advance();
      await frames(tester, 60);
      expect(sent(), isEmpty);
    });

    testWidgets('a failure after Home has gone names the child', (tester) async {
      await tapOnHome(tester);
      await frames(tester, 50);
      expect(sent(), [15]);
      router.go('/family');
      await frames(tester);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(words), findsOneWidget);
    });

    testWidgets('a failure under a page opened on top of Home names the child', (tester) async {
      await tapOnHome(tester);
      router.push('/child/$second/reports');
      await frames(tester, 55);
      expect(sent(), [15]);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(words), findsOneWidget);
      expect(find.textContaining(en.bonusFailed), findsNothing);
    });

    testWidgets('a failure on Home itself keeps its own words', (tester) async {
      await tapOnHome(tester);
      await frames(tester, 50);
      answer.complete(failure);
      await frames(tester);
      expect(notice, findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('another amount on Screen time sends the first at once and frees the Home card', (tester) async {
      await tapOnHome(tester);
      router.push('/child/$first/screen-time');
      await frames(tester, 10);
      await tap(tester, key('screenTimeRestOfToday'));
      await frames(tester, 3);
      expect(sent(), [15]);
      await frames(tester, 45);
      expect(sent(), [15, 1440]);
      answer.complete({'ok': true});
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();
      final button = tester.widget<ButtonStyleButton>(
          find.ancestor(of: extra('+15 min'), matching: find.bySubtype<ButtonStyleButton>()));
      expect(button.onPressed, isNotNull);
    });
  });

  group('internet pause (#2275)', () {
    const alex = '\u{2068}Alex\u{2069}';
    int sent(String verb) => api.calls('POST', '/v1/controls/children/$first/$verb').length;

    Future<void> onHome(WidgetTester tester) async {
      await pump(tester, '', address: '/');
      await tap(tester, key('homeActionPauseInternet-$first'));
      await frames(tester);
    }

    Future<void> onScreenTime(WidgetTester tester) async {
      await pump(tester, 'screen-time');
      await tap(tester, key('screenTimePause'));
      await frames(tester);
    }

    for (final (paused, verb, line) in [
      (false, 'pause', en.unsentChildPause(alex)),
      (true, 'resume', en.unsentChildResume(alex)),
    ]) {
      testWidgets('a failed $verb after leaving Screen time names the child', (tester) async {
        internetPaused = paused;
        await onScreenTime(tester);
        expect(sent(verb), 1);
        router.go('/child/$second/reports');
        await frames(tester);
        answer.complete(failure);
        await frames(tester);
        expect(find.text(line), findsOneWidget);
        await tester.tap(find.text(en.unsavedChildChangeOpen));
        await tester.pumpAndSettle();
        expect(router.routerDelegate.currentConfiguration.last.matchedLocation, '/child/$first/screen-time');
        expect(sent(verb), 1);
      });

      testWidgets('a failed $verb from Home names the child, Home gone or covered', (tester) async {
        internetPaused = paused;
        await onHome(tester);
        expect(sent(verb), 1);
        router.push('/child/$second/reports');
        await frames(tester);
        answer.complete(failure);
        await frames(tester);
        expect(find.text(line), findsOneWidget);
        expect(find.text(en.internetChangeFailed), findsNothing);
      });
    }

    testWidgets('another child chip counts as moving on', (tester) async {
      await onScreenTime(tester);
      await tester.tap(find.byType(ChoiceChip).last);
      await frames(tester);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(en.unsentChildPause(alex)), findsOneWidget);
    });

    testWidgets('on the same page the old words stay', (tester) async {
      await onScreenTime(tester);
      answer.complete(failure);
      await frames(tester);
      expect(notice, findsNothing);
      expect(find.text(en.commandFailed), findsOneWidget);
    });

    testWidgets('on Home the old words stay', (tester) async {
      await onHome(tester);
      answer.complete(failure);
      await frames(tester);
      expect(notice, findsNothing);
      expect(find.text(en.internetChangeFailed), findsOneWidget);
    });

    for (final (name, start) in [('Home', onHome), ('Screen time', onScreenTime)]) {
      testWidgets('a pause from $name that works after leaving says nothing', (tester) async {
        await start(tester);
        router.go('/family');
        await frames(tester);
        answer.complete({'ok': true});
        await frames(tester);
        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a pause from $name that fails after a sign-out says nothing', (tester) async {
        await start(tester);
        router.go('/family');
        await frames(tester);
        container.read(sessionScopeControllerProvider).advance();
        answer.complete(failure);
        await frames(tester);
        expect(notice, findsNothing);
      });
    }

    testWidgets('the older Home (without P-07) names the child too', (tester) async {
      await pump(tester, '', address: '/', newHome: false);
      await tap(tester, find.byType(InternetPill).first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, en.pause));
      await frames(tester);
      expect(sent('pause'), 1);
      router.go('/family');
      await frames(tester);
      answer.complete(failure);
      await frames(tester);
      expect(find.text(en.unsentChildPause(alex)), findsOneWidget);
    });
  });
}

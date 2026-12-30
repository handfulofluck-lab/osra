import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// One child's rules on a server that checks versions the way `services/api/src/routes/rules.ts` does.
class _ServerRules {
  _ServerRules(this.childId, this.version, this.contacts);

  final String childId;
  int version;
  List<String> contacts;
  final List<Map<String, dynamic>> saves = [];

  /// Answers the next PATCH instead of the server's own logic.
  FakeRoute? nextPatch;

  /// Answers every GET while set.
  Object? getFailure;

  Map<String, dynamic> get json => {
        ...ruleSetPayload(childId, contactAllowlist: contacts),
        'rulesVersion': version,
        'socialMonitoringOrigin': 'submitted',
      };

  /// Another guardian saves first.
  void changedElsewhere({List<String>? contacts}) {
    version++;
    this.contacts = contacts ?? this.contacts;
  }

  Object? patch(RecordedRequest req) {
    saves.add(Map<String, dynamic>.from(req.body));
    final once = nextPatch;
    nextPatch = null;
    if (once != null) return once(req);
    final expected = req.body['expectedRulesVersion'];
    if (expected != null && expected != version) {
      return FakeHttpError(409, {'error': 'rules_version_conflict', 'currentRulesVersion': version});
    }
    contacts = [...(req.body['contactAllowlist'] as List? ?? contacts).cast<String>()];
    version++;
    return json;
  }
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late _ServerRules a;
  late _ServerRules b;
  late FakeApiClient api;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
    a = _ServerRules('child-1', 4, ['111']);
    b = _ServerRules('child-2', 7, ['222']);
    api = FakeApiClient({
      ...standardRoutes(),
      for (final s in [a, b]) ...{
        'GET /v1/rules/${s.childId}': (_) => s.getFailure ?? s.json,
        'PATCH /v1/rules/${s.childId}': s.patch,
        'GET /v1/controls/children/${s.childId}/status': (_) => {'paused': false},
        'POST /v1/controls/children/${s.childId}/bonus': (_) => {'ok': true},
      },
    });
  });

  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  ProviderContainer containerFor(FakeApiClient client) {
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(client),
      clockProvider.overrideWithValue(() => DateTime(2026, 11, 26, 10)),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  Widget app(ProviderContainer container, Widget home) => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          scaffoldMessengerKey: appMessengerKey,
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        ),
      );

  Widget contacts(ProviderContainer container, String? childId) => app(
        container,
        Scaffold(
          body: SingleChildScrollView(
            child: childId == null ? const SizedBox() : AllowlistSection(childId: childId),
          ),
        ),
      );

  Finder chip(String number) => find.widgetWithText(InputChip, number);

  Future<void> add(WidgetTester tester, String number) async {
    await tester.enterText(find.byType(TextField), number);
    await tester.tap(find.byTooltip(en.add));
    await tester.pump();
  }

  Future<void> remove(WidgetTester tester, String number) async {
    tester.widget<InputChip>(chip(number)).onDeleted!();
    await tester.pump();
  }

  Future<void> save(WidgetTester tester, {bool settle = true}) async {
    await tester.tap(find.text(en.saveAllowlist));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  VoidCallback retryAction(WidgetTester tester) =>
      tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed;

  group('trusted contacts', () {
    testWidgets('another child shows and saves only its own numbers', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      await add(tester, '333');
      await tester.enterText(find.byType(TextField), '444');

      await tester.pumpWidget(contacts(container, 'child-2'));
      await tester.pumpAndSettle();

      expect(chip('222'), findsOneWidget);
      expect(chip('111'), findsNothing);
      expect(chip('333'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);

      // #2550: nothing was changed for this child yet, so there is nothing to save.
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('socialSaveAllowlist'))).onPressed, isNull);
      await add(tester, '555');
      await save(tester);
      expect(a.saves, isEmpty);
      expect(b.saves.single['contactAllowlist'], ['222', '555']);
      expect(b.saves.single['expectedRulesVersion'], 7);
    });

    testWidgets('a save that finishes after the switch stays with its own child', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      final gate = Completer<Object?>();
      a.nextPatch = (_) => FakeDeferred(gate.future);
      await add(tester, '333');
      await save(tester, settle: false);
      expect(a.saves, hasLength(1));

      await tester.pumpWidget(contacts(container, 'child-2'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await add(tester, '555');
      a.changedElsewhere(contacts: ['111', '333']);
      gate.complete(a.json);
      await tester.pumpAndSettle();

      expect(b.saves, isEmpty);
      expect(chip('222'), findsOneWidget);
      expect(chip('555'), findsOneWidget);
      expect(find.text(en.allowlistSaved), findsNothing);

      // The first child's stored rules moved, so coming back must not show the copy from before the save.
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      expect(chip('333'), findsOneWidget);
      expect(chip('555'), findsNothing);
    });

    for (final (name, path) in [
      ('another child', ['child-2']),
      ('another child and back', ['child-2', 'child-1']),
      ('leaving the page', [null]),
    ]) {
      testWidgets('Retry of a failed save does nothing after $name', (tester) async {
        tall(tester);
        final container = containerFor(api);
        await tester.pumpWidget(contacts(container, 'child-1'));
        await tester.pumpAndSettle();
        a.nextPatch = (_) => const FakeHttpError(500, {'error': 'internal'});
        await add(tester, '333');
        await save(tester);
        expect(find.text(en.saveFailedServer), findsOneWidget);
        expect(chip('333'), findsOneWidget);
        final stale = retryAction(tester);

        for (final childId in path) {
          await tester.pumpWidget(contacts(container, childId));
          await tester.pumpAndSettle();
        }
        expect(find.byType(SnackBar), findsNothing);
        stale();
        await tester.pumpAndSettle();
        expect(a.saves, hasLength(1));
        expect(b.saves, isEmpty);
      });
    }

    testWidgets('Retry on the same child sends the same change again', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      a.nextPatch = (_) => const FakeHttpError(500, {'error': 'internal'});
      await add(tester, '333');
      await save(tester);
      retryAction(tester)();
      await tester.pumpAndSettle();
      expect(a.saves, hasLength(2));
      expect(a.contacts, ['111', '333']);
    });

    testWidgets("another guardian's numbers are kept, and the second save waits for the parent", (tester) async {
      tall(tester);
      a.contacts = ['111', '999'];
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      await add(tester, '333');
      await remove(tester, '999');
      a.changedElsewhere(contacts: ['777', '999']);

      await save(tester);
      expect(a.saves, hasLength(1), reason: 'the list changed, so nothing may be sent again by itself');
      expect(a.contacts, ['777', '999']);
      expect(find.text(en.saveFailedServer), findsOneWidget);
      expect(chip('777'), findsOneWidget);
      expect(chip('333'), findsOneWidget);
      expect(chip('111'), findsNothing);
      expect(chip('999'), findsNothing);

      await save(tester);
      expect(a.saves.last, {
        'contactAllowlist': ['777', '333'],
        'expectedRulesVersion': 5,
      });
      expect(a.contacts, ['777', '333']);
    });

    testWidgets('an unrelated rule change does not cost the parent a second tap', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      await add(tester, '333');
      a.changedElsewhere();
      await save(tester);
      expect([for (final s in a.saves) s['expectedRulesVersion']], [4, 5]);
      expect(a.contacts, ['111', '333']);
      expect(find.text(en.allowlistSaved), findsOneWidget);
    });

    testWidgets('a conflict whose reload fails sends nothing more and keeps the edit', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      await add(tester, '333');
      a.changedElsewhere(contacts: ['777']);
      a.getFailure = const FakeHttpError(500, {'error': 'internal'});
      await save(tester);
      expect(a.saves, hasLength(1));
      expect(find.text(en.saveAllowlist), findsNothing);

      retryAction(tester)();
      await tester.pumpAndSettle();
      expect(a.saves, hasLength(1), reason: 'no list to build on, so Retry may only read again');

      a.getFailure = null;
      container.invalidate(rulesProvider('child-1'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(chip('777'), findsOneWidget);
      expect(chip('333'), findsOneWidget);
    });

    testWidgets('a number changed while a save is on its way is still there to save', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      final gate = Completer<Object?>();
      a.nextPatch = (_) => FakeDeferred(gate.future);
      await add(tester, '333');
      await save(tester, settle: false);
      await add(tester, '444');
      await remove(tester, '333');
      a.changedElsewhere(contacts: ['111', '333']);
      gate.complete(a.json);
      await tester.pumpAndSettle();
      expect(chip('444'), findsOneWidget);
      expect(chip('333'), findsNothing);
      await save(tester);
      expect(a.contacts, ['111', '444']);
    });

    testWidgets('an answer after sign-out shows no notice', (tester) async {
      tall(tester);
      final container = containerFor(api);
      await tester.pumpWidget(contacts(container, 'child-1'));
      await tester.pumpAndSettle();
      final gate = Completer<Object?>();
      a.nextPatch = (_) => FakeDeferred(gate.future);
      await save(tester, settle: false);
      await container.read(sessionScopeControllerProvider).advance();
      gate.complete(a.json);
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('one page per child', () {
    Future<GoRouter> pumpRouter(WidgetTester tester, String location) async {
      final router = GoRouter(initialLocation: location, routes: appRoutes);
      addTearDown(router.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: containerFor(api),
        child: MaterialApp.router(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ));
      await tester.pumpAndSettle();
      return router;
    }

    testWidgets('unsaved rules of one child are not on the next child', (tester) async {
      tall(tester);
      final router = await pumpRouter(tester, '/child/child-1/rules');
      FilledButton saveButton() => tester.widget(find.byKey(const ValueKey('rules-save-button')));
      await tester.tap(find.byKey(const ValueKey('bedtimeEnabledSwitch')));
      await tester.pumpAndSettle();
      expect(saveButton().onPressed, isNotNull);

      router.go('/child/child-2/rules');
      await tester.pumpAndSettle();
      expect(saveButton().onPressed, isNull);
      expect(a.saves, isEmpty);
      expect(b.saves, isEmpty);
    });

    test('every address about a child gives each child a page of their own', () {
      final childRoutes = appRoutes.whereType<GoRoute>().where((r) => r.path.startsWith('/child/:id')).toList();
      expect(childRoutes, hasLength(greaterThanOrEqualTo(13)));
      for (final route in childRoutes) {
        Key? keyFor(String id) => route.builder!(_NoContext(), _FakeRouterState(id)).key;
        expect(keyFor('child-1'), isNotNull, reason: route.path);
        expect(keyFor('child-1'), keyFor('child-1'), reason: route.path);
        expect(keyFor('child-1'), isNot(keyFor('child-2')), reason: route.path);
      }
    });
  });

  group('screen time chips', () {
    Future<void> pumpScreenTime(WidgetTester tester) async {
      tall(tester);
      await tester.pumpWidget(app(containerFor(api), const ScreenTimeScreen(childId: 'child-1')));
      await tester.pumpAndSettle();
    }

    Future<void> pickSecondChild(WidgetTester tester) async {
      final chips = find.byType(ChoiceChip);
      expect(chips, findsNWidgets(2));
      await tester.tap(chips.last);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('Retry of a failed limit goes to the child it was meant for', (tester) async {
      await pumpScreenTime(tester);
      a.nextPatch = (_) => const FakeHttpError(500, {'error': 'internal'});
      await tester.tap(find.byKey(const ValueKey('screenTimeMore-schoolDays')));
      await tester.pumpAndSettle();
      await pickSecondChild(tester);
      retryAction(tester)();
      await tester.pumpAndSettle();
      expect(b.saves, isEmpty);
      expect(a.saves, hasLength(2));
      expect(a.saves.last, a.saves.first);
    });

    testWidgets('extra time held for Undo goes to the child it was tapped for', (tester) async {
      await pumpScreenTime(tester);
      await tester.tap(find.byKey(const ValueKey('screenTimeRestOfToday')));
      await tester.pump();
      await pickSecondChild(tester);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-2/bonus'), isEmpty);
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), hasLength(1));
    });

    testWidgets('Retry of failed extra time goes to the child it was meant for', (tester) async {
      var failed = false;
      api = FakeApiClient({
        ...standardRoutes(),
        for (final id in ['child-1', 'child-2'])
          'GET /v1/controls/children/$id/status': (_) => {'paused': false},
        'POST /v1/controls/children/child-2/bonus': (_) => {'ok': true},
        'POST /v1/controls/children/child-1/bonus': (_) {
          if (failed) return {'ok': true};
          failed = true;
          return const FakeHttpError(500, {'error': 'internal'});
        },
      });
      await pumpScreenTime(tester);
      await tester.tap(find.byKey(const ValueKey('screenTimeAdd15')));
      await tester.pumpAndSettle();
      await pickSecondChild(tester);
      retryAction(tester)();
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-2/bonus'), isEmpty);
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), hasLength(2));
    });

    testWidgets("No limit off never restores the other child's limit", (tester) async {
      final noLimit = {
        ...b.json,
        'screenTime': {...(b.json['screenTime'] as Map), 'dailyLimitMinutes': 1440, 'weekendLimitMinutes': 1440},
      };
      b.getFailure = noLimit;
      await pumpScreenTime(tester);
      await pickSecondChild(tester);
      await tester.pumpAndSettle();
      for (final row in ['schoolDays', 'weekend']) {
        await tester.tap(find.byKey(ValueKey('screenTimeNoLimit-$row')));
        await tester.pumpAndSettle();
      }
      expect(a.saves, isEmpty);
      // 180 is the screen's own fallback. The first child has 120 and 240.
      expect(b.saves, [
        {'screenTime': {'dailyLimitMinutes': 180}},
        {'screenTime': {'weekendLimitMinutes': 180}},
      ]);
    });
  });

  testWidgets('signing out clears every notice, shown or waiting, and keeps later ones', (tester) async {
    await tester.pumpWidget(app(containerFor(api), const Scaffold()));
    final messenger = appMessengerKey.currentState!;
    for (final text in ['old shown', 'old waiting']) {
      messenger.showSnackBar(SnackBar(content: Text(text)));
    }
    await tester.pumpAndSettle();
    expect(find.text('old shown'), findsOneWidget);
    clearSessionSnackBars();
    messenger.showSnackBar(const SnackBar(content: Text('new')));
    await tester.pump();
    expect(find.text('old shown'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('old waiting'), findsNothing);
    expect(find.text('new'), findsOneWidget);
  });
}

class _NoContext extends Fake implements BuildContext {}

class _FakeRouterState extends Fake implements GoRouterState {
  _FakeRouterState(this.id);

  final String id;

  @override
  Map<String, String> get pathParameters => {'id': id};

  @override
  Uri get uri => Uri(path: '/child/$id');

  @override
  Object? get extra => null;
}

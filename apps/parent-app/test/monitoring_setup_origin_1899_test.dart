import 'dart:async';

import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'social_app_fixtures.dart';

const serverShapedDefaults = <String, bool>{
  'whatsapp': true,
  'instagram': true,
  'tiktok': true,
  'snapchat': true,
  'twitter': true,
  'discord': true,
  'roblox': true,
  'line': true,
  'youtube': true,
  'telegram': true,
  'reddit': true,
  'messenger': true,
  'sms': true,
  'in_app_search': false,
};

void main() {
  Future<FakeApiClient> pump(
    WidgetTester tester, {
    String? origin,
    bool includeOrigin = true,
    bool inventory = true,
    int? rulesVersion,
    Map<String, bool>? storedSocial,
    FakeApiClient? apiOverride,
  }) async {
    final rules = <String, dynamic>{
      ...ruleSetPayload('child-1',
          socialMonitoring: storedSocial ?? serverShapedDefaults),
      if (includeOrigin) 'socialMonitoringOrigin': origin,
      'rulesVersion': rulesVersion,
    };
    final api = apiOverride ??
        FakeApiClient({
          ...standardRoutes(),
          'GET /v1/rules/child-1': (_) => rules,
          'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
                apps: inventory ? socialInventory({'whatsapp', 'youtube'}) : [],
                reportedAt: inventory ? '2026-12-14T00:00:00.000Z' : null,
              ),
          'PATCH /v1/rules/child-1': (req) => {
                ...req.body,
                'socialMonitoringOrigin': 'submitted',
                'rulesVersion': 1,
              },
        });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();
    if (inventory) {
      final group =
          find.byKey(const ValueKey('setupMonitoringNotInstalledGroup'));
      await tester.ensureVisible(group);
      await tester.pumpAndSettle();
      await tester.tap(group);
      await tester.pumpAndSettle();
    }
    return api;
  }

  bool xSelected(WidgetTester tester) =>
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_twitter')))
          .value ==
      true;

  testWidgets('seeded server-shaped defaults leave absent X unselected',
      (tester) async {
    // Mutant: ignoring provenance and treating twitter=true as explicit selects uninstalled X.
    await pump(tester, origin: 'seeded');
    expect(xSelected(tester), isFalse);
  });

  testWidgets('submitted server-shaped values preserve explicit X on',
      (tester) async {
    await pump(tester, origin: 'submitted');
    expect(xSelected(tester), isTrue);
  });

  testWidgets('explicit unknown preserves ambiguous saved X on',
      (tester) async {
    await pump(tester, origin: 'unknown');
    expect(xSelected(tester), isTrue);
  });

  testWidgets('an old API missing the field keeps compatibility behavior',
      (tester) async {
    // Missing field is not the same as explicit unknown from a new API.
    await pump(tester, includeOrigin: false);
    expect(xSelected(tester), isTrue);
  });

  testWidgets('seeded pre-inventory defaults remain on', (tester) async {
    await pump(tester, origin: 'seeded', inventory: false);
    expect(xSelected(tester), isTrue);
  });

  Future<void> tapSetupContinue(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('setupMonitoringContinue'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'seeded no-row Setup Continue sends version zero and explicit selection intent',
      (tester) async {
    // Mutant: omitting either field leaves the server unable to distinguish a first deliberate save.
    final api = await pump(tester, origin: 'seeded');
    await tapSetupContinue(tester);
    final patches = api.calls('PATCH', '/v1/rules/child-1');
    expect(patches, hasLength(1));
    expect(patches.single.body['expectedRulesVersion'], 0);
    expect(patches.single.body['socialMonitoringSelection'], isTrue);
  });

  testWidgets('legacy no-row Setup Continue sends neither new wire key',
      (tester) async {
    final api = await pump(tester, includeOrigin: false);
    await tapSetupContinue(tester);
    final patches = api.calls('PATCH', '/v1/rules/child-1');
    expect(patches, hasLength(1));
    expect(patches.single.body.containsKey('expectedRulesVersion'), isFalse);
    expect(
        patches.single.body.containsKey('socialMonitoringSelection'), isFalse);
  });

  Future<(FakeApiClient, List<Map<String, dynamic>>)> pumpSocialSave(
    WidgetTester tester, {
    required bool seeded,
  }) async {
    var currentRules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      if (seeded) 'socialMonitoringOrigin': 'seeded',
      'rulesVersion': null,
    };
    final writes = <Map<String, dynamic>>[];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => currentRules,
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'PUT /v1/rules/child-1': (req) {
        writes.add(req.body);
        if (seeded && writes.length == 1) {
          currentRules = {
            ...ruleSetPayload('child-1', socialMonitoring: {
              ...serverShapedDefaults,
              'twitter': false,
            }),
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': 1,
          };
          return const FakeHttpError(409, {
            'error': 'rules_version_conflict',
            'currentRulesVersion': 1,
          });
        }
        currentRules = {
          ...req.body,
          if (seeded) 'socialMonitoringOrigin': 'submitted',
          if (seeded) 'rulesVersion': 2,
        };
        return currentRules;
      },
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: MonitoringTogglesSection(childId: 'child-1'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final whatsapp = find.byKey(const ValueKey('socialAppRow-whatsapp'));
    await tester.ensureVisible(whatsapp);
    await tester.tap(whatsapp);
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('socialSaveMonitoring'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    return (api, writes);
  }

  testWidgets(
      'seeded no-row Social Save sends zero then one with explicit intent across 409 retry',
      (tester) async {
    // Mutant: dropping the marker or deriving zero without explicit seeded provenance fails these pairs.
    final (_, writes) = await pumpSocialSave(tester, seeded: true);
    expect(writes, hasLength(2));
    expect(writes[0]['expectedRulesVersion'], 0);
    expect(writes[0]['socialMonitoringSelection'], isTrue);
    expect(writes[1]['expectedRulesVersion'], 1);
    expect(writes[1]['socialMonitoringSelection'], isTrue);
    final retriedSocial =
        Map<String, dynamic>.from(writes[1]['socialMonitoring'] as Map);
    expect(retriedSocial['whatsapp'], isFalse);
    expect(retriedSocial['twitter'], isFalse);
  });

  testWidgets('legacy no-row Social Save sends neither new wire key',
      (tester) async {
    final (_, writes) = await pumpSocialSave(tester, seeded: false);
    expect(writes, hasLength(1));
    expect(writes.single.containsKey('expectedRulesVersion'), isFalse);
    expect(writes.single.containsKey('socialMonitoringSelection'), isFalse);
    final social =
        Map<String, dynamic>.from(writes.single['socialMonitoring'] as Map);
    expect(social['whatsapp'], isFalse);
  });

  for (final origin in ['submitted', 'unknown']) {
    testWidgets('$origin setup restores every saved choice before Continue',
        (tester) async {
      final saved = <String, bool>{
        ...serverShapedDefaults,
        'whatsapp': false,
        'instagram': true,
      };
      final api = await pump(tester,
          origin: origin, rulesVersion: 4, storedSocial: saved);
      await tapSetupContinue(tester);
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      final social = Map<String, dynamic>.from(
          patches.single.body['socialMonitoring'] as Map);
      expect(social['whatsapp'], isFalse);
      expect(social['instagram'], isTrue);
    });
  }

  testWidgets('saved-choice restoration protects a deliberate setup edit',
      (tester) async {
    final saved = <String, bool>{...serverShapedDefaults, 'whatsapp': false};
    final api = await pump(tester,
        origin: 'submitted', rulesVersion: 4, storedSocial: saved);
    final youtube = find.byKey(const ValueKey('setupMonitoring_youtube'));
    await tester.ensureVisible(youtube);
    await tester.tap(youtube);
    await tester.pumpAndSettle();
    await tapSetupContinue(tester);
    final social = Map<String, dynamic>.from(
      api.calls('PATCH', '/v1/rules/child-1').single.body['socialMonitoring']
          as Map,
    );
    expect(social['whatsapp'], isFalse);
    expect(social['instagram'], isTrue);
    expect(social['youtube'], isFalse);
  });

  FakeApiClient setupConflictApi(
    List<Map<String, dynamic>> writes, {
    required bool failReload,
    bool established = false,
  }) {
    final nextVersion = established ? 5 : 1;
    var currentRules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      'socialMonitoringOrigin': established ? 'submitted' : 'seeded',
      'rulesVersion': established ? 4 : null,
    };
    var getCount = 0;
    return FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) {
        getCount++;
        if (failReload && getCount > 1) return const FakeHttpError(500);
        return currentRules;
      },
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'PATCH /v1/rules/child-1': (req) {
        writes.add(req.body);
        if (writes.length == 1) {
          currentRules = {
            ...ruleSetPayload('child-1', socialMonitoring: {
              ...serverShapedDefaults,
              'whatsapp': false,
              'twitter': false,
            }),
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': nextVersion,
          };
          return FakeHttpError(409, {
            'error': 'rules_version_conflict',
            'currentRulesVersion': nextVersion,
          });
        }
        return {
          ...req.body,
          'socialMonitoringOrigin': 'submitted',
          'rulesVersion': nextVersion + 1,
        };
      },
    });
  }

  testWidgets(
      'setup conflict reloads and explicit retry uses the fresh version with edits intact',
      (tester) async {
    final writes = <Map<String, dynamic>>[];
    final api = setupConflictApi(writes, failReload: false);
    await pump(tester, apiOverride: api);
    final youtube = find.byKey(const ValueKey('setupMonitoring_youtube'));
    await tester.ensureVisible(youtube);
    await tester.tap(youtube);
    await tester.pumpAndSettle();
    await tapSetupContinue(tester);
    expect(writes, hasLength(1));
    expect(api.calls('GET', '/v1/rules/child-1'), hasLength(2));
    final retry = find.byType(SnackBarAction);
    expect(retry, findsOneWidget);
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.saveFailedServer), findsOneWidget);
    expect(find.text(en.saveFailed), findsNothing);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(writes, hasLength(2));
    expect(writes[1]['expectedRulesVersion'], 1);
    expect(writes[1]['socialMonitoringSelection'], isTrue);
    final social =
        Map<String, dynamic>.from(writes[1]['socialMonitoring'] as Map);
    expect(social['youtube'], isFalse);
    expect(social['twitter'], isFalse);
  });

  testWidgets('setup conflict with failed reload cannot advance or write again',
      (tester) async {
    final writes = <Map<String, dynamic>>[];
    final api = setupConflictApi(writes, failReload: true);
    await pump(tester, apiOverride: api);
    await tapSetupContinue(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(api.calls('GET', '/v1/rules/child-1'), hasLength(2));
    expect(writes, hasLength(1));
    final retry = find.byType(SnackBarAction);
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    final continueButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('setupMonitoringContinue')),
    );
    expect(continueButton.onPressed, isNull);
  });

  for (final origin in ['submitted', 'unknown']) {
    testWidgets(
        '$origin setup restores saved choices even when no X key exists',
        (tester) async {
      final saved = <String, bool>{
        ...serverShapedDefaults,
        'whatsapp': false,
        'instagram': true,
      }..remove('twitter');
      final api = await pump(tester,
          origin: origin, rulesVersion: 4, storedSocial: saved);
      await tapSetupContinue(tester);
      final social = Map<String, dynamic>.from(
        api.calls('PATCH', '/v1/rules/child-1').single.body['socialMonitoring']
            as Map,
      );
      expect(social['whatsapp'], isFalse);
      expect(social['instagram'], isTrue);
    });
  }

  for (final inventory in [true, false]) {
    testWidgets(
        'setup conflict rebases untouched choices with inventory=$inventory',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final writes = <Map<String, dynamic>>[];
      final api =
          setupConflictApi(writes, failReload: false, established: true);
      await pump(tester, apiOverride: api, inventory: inventory);
      final youtube = find.byKey(const ValueKey('setupMonitoring_youtube'));
      await tester.ensureVisible(youtube);
      await tester.tap(youtube);
      await tester.pumpAndSettle();
      await tapSetupContinue(tester);
      await tester.tap(find.byType(SnackBarAction));
      await tester.pumpAndSettle();
      expect(writes, hasLength(2));
      expect(writes[1]['expectedRulesVersion'], 5);
      final social =
          Map<String, dynamic>.from(writes[1]['socialMonitoring'] as Map);
      expect(social['youtube'], isFalse);
      expect(social['whatsapp'], isFalse);
      expect(social['twitter'], isFalse);
    });
  }

  testWidgets('child switch before retry never submits the prior child choices',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var child1Rules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      'socialMonitoringOrigin': 'submitted',
      'rulesVersion': 4,
    };
    final child2Social = <String, bool>{
      ...serverShapedDefaults,
      'whatsapp': false,
      'instagram': false,
      'twitter': false,
      'youtube': true,
    };
    final child1Writes = <Map<String, dynamic>>[];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => child1Rules,
      'GET /v1/rules/child-2': (_) => {
            ...ruleSetPayload('child-2', socialMonitoring: child2Social),
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': 7,
          },
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'GET /v1/devices/dev-2/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'PATCH /v1/rules/child-1': (req) {
        child1Writes.add(req.body);
        child1Rules = {
          ...ruleSetPayload('child-1', socialMonitoring: {
            ...serverShapedDefaults,
            'whatsapp': false,
            'twitter': false,
          }),
          'socialMonitoringOrigin': 'submitted',
          'rulesVersion': 5,
        };
        return const FakeHttpError(409, {
          'error': 'rules_version_conflict',
          'currentRulesVersion': 5,
        });
      },
      'PATCH /v1/rules/child-2': (req) => {
            ...req.body,
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': 8,
          },
    });
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    Widget harness(String childId) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SetupMonitoringScreen(childId: childId),
          ),
        );
    await tester.pumpWidget(harness('child-1'));
    await tester.pumpAndSettle();
    final youtube = find.byKey(const ValueKey('setupMonitoring_youtube'));
    await tester.ensureVisible(youtube);
    await tester.tap(youtube);
    await tester.pumpAndSettle();
    await tapSetupContinue(tester);
    expect(child1Writes, hasLength(1));
    expect(api.calls('GET', '/v1/rules/child-1'), hasLength(2));

    await tester.pumpWidget(harness('child-2'));
    await tester.pumpAndSettle();
    await tapSetupContinue(tester);
    final child2Writes = api.calls('PATCH', '/v1/rules/child-2');
    expect(child2Writes, hasLength(1));
    expect(child2Writes.single.body['expectedRulesVersion'], 7);
    final social = Map<String, dynamic>.from(
        child2Writes.single.body['socialMonitoring'] as Map);
    expect(social['whatsapp'], isFalse);
    expect(social['instagram'], isFalse);
    expect(social['twitter'], isFalse);
    expect(social['youtube'], isTrue);
  });

  FakeApiClient switchResponseApi({Completer<Object?>? deferredA}) {
    var child1Rules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      'socialMonitoringOrigin': 'submitted',
      'rulesVersion': 4,
    };
    var child1Writes = 0;
    return FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => child1Rules,
      'GET /v1/rules/child-2': (_) => {
            ...ruleSetPayload('child-2',
                socialMonitoring: serverShapedDefaults),
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': 7,
          },
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'GET /v1/devices/dev-2/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'PATCH /v1/rules/child-1': (req) {
        child1Writes++;
        if (deferredA != null) return FakeDeferred(deferredA.future);
        if (child1Writes == 1) {
          child1Rules = {
            ...child1Rules,
            'rulesVersion': 5,
          };
          return const FakeHttpError(409, {
            'error': 'rules_version_conflict',
            'currentRulesVersion': 5,
          });
        }
        return {
          ...req.body,
          'socialMonitoringOrigin': 'submitted',
          'rulesVersion': 6
        };
      },
      'PATCH /v1/rules/child-2': (req) => {
            ...req.body,
            'socialMonitoringOrigin': 'submitted',
            'rulesVersion': 8,
          },
    });
  }

  Widget switchHarness(ProviderContainer container, String childId) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SetupMonitoringScreen(childId: childId),
      ),
    );
  }

  Future<void> useLargeViewport(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  for (final returnToA in [false, true]) {
    testWidgets(
        'stale retry cannot write after child switch returnToA=$returnToA',
        (tester) async {
      await useLargeViewport(tester);
      final api = switchResponseApi();
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(api)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(switchHarness(container, 'child-1'));
      await tester.pumpAndSettle();
      await tapSetupContinue(tester);
      expect(find.byType(SnackBarAction), findsOneWidget);
      final retained =
          tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed;

      await tester.pumpWidget(switchHarness(container, 'child-2'));
      await tester.pumpAndSettle();
      if (returnToA) {
        await tester.pumpWidget(switchHarness(container, 'child-1'));
        await tester.pumpAndSettle();
      }
      final retry = find.byType(SnackBarAction);
      if (retry.evaluate().isNotEmpty) {
        await tester.tap(retry);
        await tester.pumpAndSettle();
      }
      retained();
      await tester.pumpAndSettle();
      expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
      expect(api.calls('PATCH', '/v1/rules/child-2'), isEmpty);
      expect(
          container.read(onboardingProvider).step, isNot(OnboardingStep.done));
    });
  }

  testWidgets(
      'late save completion after child switch has no route or sibling effects',
      (tester) async {
    await useLargeViewport(tester);
    final deferredA = Completer<Object?>();
    final api = switchResponseApi(deferredA: deferredA);
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(switchHarness(container, 'child-1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));

    await tester.pumpWidget(switchHarness(container, 'child-2'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    deferredA.complete({
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      'socialMonitoringOrigin': 'submitted',
      'rulesVersion': 5,
    });
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
    expect(api.calls('PATCH', '/v1/rules/child-2'), isEmpty);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(container.read(onboardingProvider).step, isNot(OnboardingStep.done));
  });

  for (final status in [409, 500]) {
    testWidgets(
        'late save failure ($status) after child switch names the first child',
        (tester) async {
      await useLargeViewport(tester);
      final deferredA = Completer<Object?>();
      final api = switchResponseApi(deferredA: deferredA);
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(api)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(switchHarness(container, 'child-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('unsavedChildNotice')), findsNothing);

      await tester.pumpWidget(switchHarness(container, 'child-2'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      deferredA.complete(FakeHttpError(status));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('unsavedChildNotice')), findsOneWidget);
      expect(find.textContaining('Alex'), findsWidgets);
      expect(api.calls('PATCH', '/v1/rules/child-2'), isEmpty);
    });
  }
}

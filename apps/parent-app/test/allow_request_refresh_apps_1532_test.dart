import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/access_request_actions.dart';
import 'package:familyshield_parent/features/alerts/app_alert_presentation.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'rules_editor_dirty.dart';
import 'test_app.dart';

const _youtubePkg = 'com.google.android.youtube';
const _otherPkg = 'com.example.other';

Alert _youtubeRequestAlert() => Alert(
      id: 'req-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'warning',
      category: 'app_blocked',
      title: 'Access requested',
      body: 'Child requested access to YouTube',
      metadata: const {
        'packageId': _youtubePkg,
        'appName': 'YouTube',
        'requestType': 'access',
      },
      createdAt: DateTime.utc(2026, 12, 5, 12),
      acknowledged: false,
    );

Map<String, dynamic> _rulesResponse({required bool youtubeBlocked}) {
  final base = Map<String, dynamic>.from(ruleSetPayload('child-1'));
  base['appRules'] = [
    {
      'packageId': _youtubePkg,
      'appName': 'YouTube',
      'action': youtubeBlocked ? 'block' : 'allow',
    },
  ];
  return base;
}

final _effectsProvider =
    Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// #1532: After Allow on an access-request alert, every mounted Apps view for
/// that child must update from Blocked to Allowed without restarting the app —
/// including when a server WS alert frame unmounts the request card mid-PATCH,
/// when a `rules_applied` WS frame arrives, or when ChildAppsList finishes a
/// concurrent save.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'Allow from AccessRequestActions refreshes mounted ChildAppsList even if card unmounts mid-PATCH (#1532)',
      (tester) async {
    // Mutant: using `ref.invalidate(rulesProvider(childId))` after `await api.patch(...)`
    // throws `StateError: Cannot use "ref" after the widget was disposed` when the
    // request widget unmounts during PATCH; `catch (_)` swallows it and `ChildAppsList`
    // stays stuck on 'Blocked'.
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var youtubeBlocked = true;
    var rulesGetCount = 0;
    final showRequest = ValueNotifier<bool>(true);
    addTearDown(showRequest.dispose);
    final patchCompleter = Completer<Object?>();

    final routes = standardRoutes(familyMe: familyMeTwoChildren());
    routes['GET /v1/rules/child-1'] = (_) {
      rulesGetCount += 1;
      return _rulesResponse(youtubeBlocked: youtubeBlocked);
    };
    routes['PATCH /v1/rules/child-1'] = (req) {
      final rules = (req.body['appRules'] as List<dynamic>? ?? const []);
      youtubeBlocked = rules.any(
        (r) => (r as Map)['packageId'] == _youtubePkg && r['action'] == 'block',
      );
      // Simulate server reconcileAccessRequests publishing a WS `{type: 'alert'}`
      // frame that unmounts the pending request card BEFORE PATCH returns.
      showRequest.value = false;
      return FakeDeferred(patchCompleter.future);
    };
    routes['POST /v1/alerts/req-1/ack'] = (_) => {'ok': true};

    final api = FakeApiClient(routes);
    final report = InstalledAppsReport(
      apps: const [
        InstalledApp(packageId: _youtubePkg, label: 'YouTube'),
      ],
      reportedAt: DateTime.utc(2026, 12, 5, 12),
    );
    const AppAlertIdentity identity = (
      name: 'YouTube',
      installed: InstalledApp(packageId: _youtubePkg, label: 'YouTube'),
      packageFallback: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(
          Scaffold(
            body: Column(
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: showRequest,
                  builder: (_, visible, __) => visible
                      ? AccessRequestActions(
                          alert: _youtubeRequestAlert(),
                          identity: identity,
                        )
                      : const SizedBox.shrink(),
                ),
                Expanded(
                  child: Consumer(
                    builder: (_, ref, __) {
                      final rulesAsync = ref.watch(rulesProvider('child-1'));
                      return rulesAsync.when(
                        loading: () => const SizedBox.shrink(),
                        error: (e, _) => Text('err: $e'),
                        data: (ruleSet) => SingleChildScrollView(
                          child: ChildAppsList(
                            childId: 'child-1',
                            ruleSet: ruleSet,
                            report: report,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          theme: AppTheme.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Blocked',
    );
    final fetchesBeforeAllow = rulesGetCount;

    // Tap Allow on the access request alert.
    await tester.tap(find.byKey(const ValueKey('access-allow')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // Confirm AccessRequestActions was unmounted BEFORE PATCH returned.
    expect(find.byType(AccessRequestActions), findsNothing);
    expect(youtubeBlocked, isFalse);

    // Now let PATCH finish and settle provider invalidations.
    patchCompleter.complete(_rulesResponse(youtubeBlocked: false));
    await _flush(tester);
    await tester.pumpAndSettle();

    expect(rulesGetCount, greaterThan(fetchesBeforeAllow + 1));
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Allowed',
    );
  });

  testWidgets(
      'rules_applied WS frame refreshes mounted ChildAppsList from Blocked to Allowed (#1532)',
      (tester) async {
    // Mutant: omitting `effects.invalidateRules(childId)` in `applyRealtimeMessage`
    // for `rules_applied` leaves the mounted ChildAppsList on 'Blocked'.
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var youtubeBlocked = true;
    final routes = standardRoutes(familyMe: familyMeTwoChildren());
    routes['GET /v1/rules/child-1'] = (_) =>
        _rulesResponse(youtubeBlocked: youtubeBlocked);
    final api = FakeApiClient(routes);
    final report = InstalledAppsReport(
      apps: const [InstalledApp(packageId: _youtubePkg, label: 'YouTube')],
      reportedAt: DateTime.utc(2026, 12, 5, 12),
    );
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(
          Scaffold(
            body: Consumer(
              builder: (ctx, ref, __) {
                container = ProviderScope.containerOf(ctx, listen: false);
                final rulesAsync = ref.watch(rulesProvider('child-1'));
                return rulesAsync.when(
                  loading: () => const SizedBox.shrink(),
                  error: (e, _) => Text('err: $e'),
                  data: (ruleSet) => SingleChildScrollView(
                    child: ChildAppsList(
                      childId: 'child-1',
                      ruleSet: ruleSet,
                      report: report,
                    ),
                  ),
                );
              },
            ),
          ),
          theme: AppTheme.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Blocked',
    );

    youtubeBlocked = false;
    applyRealtimeMessage(container.read(_effectsProvider), {
      'type': 'rules_applied',
      'payload': {'childId': 'child-1', 'appliedRulesVersion': 3},
    });
    await _flush(tester);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Allowed',
    );
  });

  testWidgets(
      'ChildAppsList clears optimistic rules when a fresh ruleSet arrives mid-save (#1532)',
      (tester) async {
    // Mutant: skipping `_optimistic = null` in `didUpdateWidget` while `_saving == true`
    // without clearing it in `finally` when `_optimisticBase != widget.ruleSet` leaves
    // YouTube stuck on 'Blocked' even after the parent widget delivered an updated ruleSet.
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final saveCompleter = Completer<Object?>();
    final routes = standardRoutes(familyMe: familyMeTwoChildren());
    routes['PATCH /v1/rules/child-1'] = (_) => FakeDeferred(saveCompleter.future);
    final api = FakeApiClient(routes);

    final initialRuleSet = const RuleSet(
      id: 'rules-child-1',
      childId: 'child-1',
      appRules: [
        AppRule(packageId: _youtubePkg, appName: 'YouTube', action: 'block'),
      ],
    );
    final refreshedRuleSet = const RuleSet(
      id: 'rules-child-1',
      childId: 'child-1',
      appRules: [
        AppRule(packageId: _youtubePkg, appName: 'YouTube', action: 'allow'),
        AppRule(packageId: _otherPkg, appName: 'Other', action: 'block'),
      ],
    );
    final ruleSetNotifier = ValueNotifier<RuleSet>(initialRuleSet);
    addTearDown(ruleSetNotifier.dispose);

    final report = InstalledAppsReport(
      apps: const [
        InstalledApp(packageId: _youtubePkg, label: 'YouTube'),
        InstalledApp(packageId: _otherPkg, label: 'Other'),
      ],
      reportedAt: DateTime.utc(2026, 12, 5, 12),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(
          Scaffold(
            body: SingleChildScrollView(
              child: ValueListenableBuilder<RuleSet>(
                valueListenable: ruleSetNotifier,
                builder: (_, rs, __) => ChildAppsList(
                  childId: 'child-1',
                  ruleSet: rs,
                  report: report,
                ),
              ),
            ),
          ),
          theme: AppTheme.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Blocked',
    );

    // Start a save on the other app while keeping PATCH deferred.
    await tester.tap(find.byKey(const ValueKey('appAction-block-$_otherPkg')));
    await tester.pump();

    // Deliver the updated ruleSet (YouTube now Allowed) while `_saving == true`.
    ruleSetNotifier.value = refreshedRuleSet;
    await tester.pump();

    // Finish the in-flight PATCH; ChildAppsList must drop stale `_optimistic` and show Allowed.
    saveCompleter.complete({'ok': true});
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Allowed',
    );
  });

  testWidgets(
      'leaving RulesEditorScreen while Save is in flight still refreshes another mounted rules consumer (#1532)',
      (tester) async {
    // Mutant: checking `if (!mounted) return;` before invalidating `rulesProvider(childId)`
    // in `RulesEditorScreen._save()` leaves the sibling `ChildAppsList` stuck on 'Blocked'.
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var youtubeBlocked = true;
    var rulesGetCount = 0;
    final showEditor = ValueNotifier<bool>(true);
    addTearDown(showEditor.dispose);
    final patchCompleter = Completer<Object?>();

    final routes = standardRoutes(familyMe: familyMeTwoChildren());
    routes['GET /v1/rules/child-1'] = (_) {
      rulesGetCount += 1;
      return _rulesResponse(youtubeBlocked: youtubeBlocked);
    };
    routes['PATCH /v1/rules/child-1'] = (_) {
      youtubeBlocked = false;
      // Simulate the parent leaving RulesEditorScreen while Save PATCH is in flight.
      showEditor.value = false;
      return FakeDeferred(patchCompleter.future);
    };

    final api = FakeApiClient(routes);
    final report = InstalledAppsReport(
      apps: const [InstalledApp(packageId: _youtubePkg, label: 'YouTube')],
      reportedAt: DateTime.utc(2026, 12, 5, 12),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(
          Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: showEditor,
                    builder: (_, visible, __) => visible
                        ? const RulesEditorScreen(childId: 'child-1')
                        : const SizedBox.shrink(),
                  ),
                ),
                Expanded(
                  child: Consumer(
                    builder: (_, ref, __) {
                      final rulesAsync = ref.watch(rulesProvider('child-1'));
                      return rulesAsync.when(
                        loading: () => const SizedBox.shrink(),
                        error: (e, _) => Text('err: $e'),
                        data: (ruleSet) => SingleChildScrollView(
                          child: ChildAppsList(
                            childId: 'child-1',
                            ruleSet: ruleSet,
                            report: report,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          theme: AppTheme.light,
        ),
      ),
    );
    await _flush(tester);
    await tester.pumpAndSettle();

    expect(find.byType(RulesEditorScreen), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Blocked',
    );
    final fetchesBeforeSave = rulesGetCount;

    // #1221: Save needs a changed form, so edit a limit the way a parent would.
    await dirtyRulesDraft(tester);
    // Tap Save in RulesEditorScreen; PATCH unmounts the editor before completing.
    await tester.tap(find.text('Save'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(RulesEditorScreen), findsNothing);
    expect(youtubeBlocked, isFalse);

    patchCompleter.complete({'ok': true});
    await _flush(tester);
    await tester.pumpAndSettle();

    expect(rulesGetCount, greaterThan(fetchesBeforeSave));
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('appState-$_youtubePkg'))).data,
      'Allowed',
    );
  });
}

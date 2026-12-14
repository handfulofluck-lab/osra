import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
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
  }) async {
    final rules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      if (includeOrigin) 'socialMonitoringOrigin': origin,
      if (rulesVersion != null) 'rulesVersion': rulesVersion,
    };
    final api = FakeApiClient({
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
}

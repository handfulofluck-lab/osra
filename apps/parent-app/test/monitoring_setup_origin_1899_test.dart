import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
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
  Future<void> pump(
    WidgetTester tester, {
    String? origin,
    bool includeOrigin = true,
    bool inventory = true,
  }) async {
    final rules = <String, dynamic>{
      ...ruleSetPayload('child-1', socialMonitoring: serverShapedDefaults),
      if (includeOrigin) 'socialMonitoringOrigin': origin,
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules,
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
        apps: inventory ? socialInventory({'whatsapp', 'youtube'}) : [],
        reportedAt: inventory ? '2026-12-14T00:00:00.000Z' : null,
      ),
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
      final group = find.byKey(const ValueKey('setupMonitoringNotInstalledGroup'));
      await tester.ensureVisible(group);
      await tester.pumpAndSettle();
      await tester.tap(group);
      await tester.pumpAndSettle();
    }
  }

  bool xSelected(WidgetTester tester) => tester
      .widget<CheckboxListTile>(
          find.byKey(const ValueKey('setupMonitoring_twitter')))
      .value == true;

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
}

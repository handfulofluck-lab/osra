import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/rules/web_filter_p12_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

/// #1439 (second part): unblocking an app in ChildAppsList must invalidate
/// reportSummaryProvider so WebFilterP12Screen drops the unblocked app's
/// auto-added sites immediately instead of showing a stale cached list.
void main() {
  testWidgets('unblocking Telegram refreshes WebFilterP12Screen blocked list and keeps manual sites', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var telegramBlocked = true;
    var summaryFetches = 0;

    final api = FakeApiClient({
      'GET /v1/family/me': (_) => {
            'family': {'id': 'fam-1', 'name': 'Test Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Zaid', 'birthDate': '2015-06-15'},
            ],
            'devices': [
              {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'android',
                'model': 'Flip4',
                'rulesVersion': 2,
                'appliedRulesVersion': 2,
                'setup': {
                  'reportedAt': '2026-12-03T00:00:00.000Z',
                  'stale': false,
                  'features': {'web_filter': 'ready'},
                  'missing': <String>[],
                },
              },
            ],
            'openAlerts': <dynamic>[],
          },
      'GET /v1/reports/summary': (_) {
        summaryFetches += 1;
        return {
          'childId': 'child-1',
          'days': 7,
          'totalAppMinutes': 30,
          'topApps': <dynamic>[],
          'urlVisits': 0,
          'socialConcerns': 0,
          'calls': 0,
          'sms': 0,
          'topBlockedDomains': [
            if (telegramBlocked) {'domain': 'telegram.org', 'count': 2},
            {'domain': 'manual-block.example', 'count': 1},
          ],
        };
      },
      'PATCH /v1/rules/child-1': (req) {
        final body = req.data as Map<String, dynamic>;
        final rules = (body['appRules'] as List<dynamic>? ?? const []);
        telegramBlocked = rules.any((r) => (r as Map)['packageId'] == 'org.telegram.messenger' && r['action'] == 'block');
        return {
          'id': 'rs-1',
          'childId': 'child-1',
          'screenTime': {
            'dailyLimitMinutes': 120,
            'weekendLimitMinutes': 180,
            'bedtimeStart': '21:00',
            'bedtimeEnd': '07:00',
            'schoolStart': '08:00',
            'schoolEnd': '15:00',
            'schoolDays': [1, 2, 3, 4, 5],
          },
          'webFilter': {
            'blockedCategories': <String>[],
            'allowedDomains': <String>[],
            'blockedDomains': ['manual-block.example'],
            'safeSearchEnforced': true,
            'youtubeRestrictedMode': 'strict',
          },
          'appRules': rules,
          'routines': <dynamic>[],
          'alwaysAllowedApps': <String>[],
        };
      },
    });

    final ruleSet = RuleSet(
      id: 'rs-1',
      childId: 'child-1',
      rulesVersion: 2,
      webFilter: const WebFilterRule(blockedDomains: ['manual-block.example']),
      appRules: const [
        AppRule(packageId: 'org.telegram.messenger', appName: 'Telegram', action: 'block'),
      ],
    );
    final report = InstalledAppsReport(
      apps: const [
        InstalledApp(packageId: 'org.telegram.messenger', label: 'Telegram'),
      ],
      reportedAt: DateTime.utc(2026, 12, 3),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(false),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ChildAppsList(
                    childId: 'child-1',
                    ruleSet: ruleSet,
                    report: report,
                  ),
                ),
                Expanded(
                  child: WebFilterP12Screen(
                    childId: 'child-1',
                    webFilter: ruleSet.webFilter,
                    onChanged: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Before unblock: both telegram.org (auto-blocked) and manual-block.example are shown.
    expect(find.byKey(const ValueKey('p12-recent-telegram.org')), findsOneWidget);
    expect(find.byKey(const ValueKey('p12-recent-manual-block.example')), findsOneWidget);
    final fetchesBefore = summaryFetches;

    // Tap Telegram's switch to unblock the app.
    final switchFinder = find.byType(Switch).first;
    await tester.ensureVisible(switchFinder);
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();

    // Mutant: without invalidating reportSummaryProvider in ChildAppsList._save,
    // summaryFetches stays unchanged and p12-recent-telegram.org remains on screen.
    expect(telegramBlocked, isFalse);
    expect(summaryFetches, greaterThan(fetchesBefore));
    expect(find.byKey(const ValueKey('p12-recent-telegram.org')), findsNothing);
    expect(find.byKey(const ValueKey('p12-recent-manual-block.example')), findsOneWidget);
  });
}

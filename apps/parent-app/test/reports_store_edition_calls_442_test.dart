import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'insights_rows.dart';

/// #442: OSRA Kids from Google Play has no permission for calls or texts, so Reports doesn't offer them for a
/// child whose Android phones all have that edition.
void main() {
  Map<String, dynamic> device(String id, String platform, String? edition) => {
        'id': id,
        'childId': 'child-1',
        'platform': platform,
        'model': platform == 'ios' ? 'iPhone 15' : 'Pixel 8',
        'osVersion': '16',
        'status': 'online',
        'batteryPct': 80,
        'lastSeen': DateTime.now().toUtc().toIso8601String(),
        if (edition != null) 'clientFlavour': edition,
      };

  Map<String, dynamic> family(List<Map<String, dynamic>> devices) => {
        'family': {
          'id': 'fam-1',
          'name': 'QA Family',
          'region': 'US',
          'createdAt': DateTime.now().toUtc().toIso8601String(),
        },
        'parent': {
          'id': 'par-1',
          'familyId': 'fam-1',
          'email': 'qa@osratech.com',
          'displayName': 'QA Parent',
          'role': 'owner',
          'mfaEnabled': false,
        },
        'children': [
          {
            'id': 'child-1',
            'familyId': 'fam-1',
            'displayName': 'Omar',
            'birthDate': '2015-06-15',
            'screenTimeTodayMinutes': 0,
          },
        ],
        'devices': devices,
      };

  Map<String, dynamic> summary(int calls, int sms) => {
        'totalAppMinutes': 140,
        'topApps': [
          {'packageId': 'com.example.game', 'name': 'Game', 'minutes': 140},
        ],
        'urlVisits': 0,
        'socialConcerns': 1,
        'calls': calls,
        'sms': sms,
      };

  Map<String, dynamic> insights(int calls, int sms) => {
        'childId': 'child-1',
        'days': 7,
        'totalAppMinutes': 140,
        'avgDailyMinutes': 20,
        'categories': const <Map<String, dynamic>>[],
        'apps': const <Map<String, dynamic>>[],
        'trend': const <Map<String, dynamic>>[],
        'timeline': const <Map<String, dynamic>>[],
        'summary': summary(calls, sms),
      };

  Future<void> pump(
    WidgetTester tester,
    List<Map<String, dynamic>> devices, {
    required bool legacy,
    int calls = 0,
    int sms = 0,
  }) async {
    tester.view.physicalSize = const Size(393, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(familyMe: family(devices)),
      'GET /v1/reports/insights': (_) =>
          legacy ? const FakeHttpError(404) : insights(calls, sms),
      'GET /v1/reports/summary': (_) => summary(calls, sms),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ReportsScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();
    await tapInsightsRow(tester, insightsSocialRow);
  }

  // The number of places that speak of calls: the row's title, its counts and the pills under Social.
  void expectCalls(WidgetTester tester, bool offered) {
    expect(find.byKey(insightsCallsRow), offered ? findsOneWidget : findsNothing);
    expect(find.byIcon(Icons.call_outlined), offered ? findsOneWidget : findsNothing);
    expect(find.byIcon(Icons.sms_outlined), offered ? findsOneWidget : findsNothing);
    expect(find.textContaining('SMS'), offered ? findsWidgets : findsNothing);
    // The rest of the page stays.
    expect(find.byKey(insightsSocialRow), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
  }

  for (final legacy in [false, true]) {
    group(legacy ? 'older server' : 'Insights', () {
      // Mutant: drop showsCalls and the row and both pills come back.
      testWidgets('a child with only the store edition: no calls or texts', (tester) async {
        await pump(tester, [device('d1', 'android', 'play')], legacy: legacy);
        expectCalls(tester, false);
      });

      // Mutant: `every` over all devices instead of the Android ones.
      testWidgets('a store phone and an iPhone: neither reports calls', (tester) async {
        await pump(
          tester,
          [device('d1', 'android', 'play'), device('d2', 'ios', null)],
          legacy: legacy,
        );
        expectCalls(tester, false);
      });

      // Mutant: `any` instead of `every` hides what the Full phone reports.
      testWidgets('a store phone and a phone with Full: as before', (tester) async {
        await pump(
          tester,
          [device('d1', 'android', 'play'), device('d2', 'android', 'full')],
          legacy: legacy,
        );
        expectCalls(tester, true);
      });

      testWidgets('a phone that never named its edition: as before', (tester) async {
        await pump(tester, [device('d1', 'android', null)], legacy: legacy);
        expectCalls(tester, true);
      });

      // Mutant: hiding by the edition alone takes away what the phone sent while it had Full.
      testWidgets('a store phone with older calls or texts: they stay open', (tester) async {
        await pump(tester, [device('d1', 'android', 'play')], legacy: legacy, calls: 2);
        expectCalls(tester, true);
        await tester.pumpWidget(const SizedBox());
        await pump(tester, [device('d1', 'android', 'play')], legacy: legacy, sms: 1);
        expectCalls(tester, true);
      });
    });
  }
}

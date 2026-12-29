import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/app_alert_presentation.dart';
import 'package:familyshield_parent/features/alerts/blocked_attempt_text.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

/// #599: iPhone shield "Request access" alerts (non-daily-limit shields) send
/// `category: "app_blocked"`, `title: "Child asked for access"` with no packageId/appName.
/// They must render their own localized title/body, link to Edit rules, never show Allow / Keep
/// blocked (no StateError), and carry the same localized title in local notifications.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Alert iphoneRequestAlert({
    String id = 'al-iphone-req',
    Map<String, dynamic> metadata = const {
      'bodyKey': 'alertBodyIphoneAccessRequest',
      'bodyParams': {'childName': 'Maya'},
    },
    int attemptCount = 1,
  }) =>
      Alert(
        id: id,
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'app_blocked',
        title: 'Child asked for access',
        body: 'Child tapped "Request access" on a shield screen.',
        metadata: metadata,
        createdAt: DateTime.utc(2026, 12, 29, 10, 0),
        acknowledged: false,
        attemptCount: attemptCount,
      );

  test('#599 classification keeps iPhone access requests apart from isAccessRequestAlert and grouped attempts',
      () {
    // Mutant: treat iPhone request as isAccessRequestAlert -> renders Allow/Keep blocked and throws StateError without packageId.
    final req = iphoneRequestAlert(metadata: const {});
    expect(isIphoneAccessRequestAlert(req), isTrue);
    expect(isAccessRequestAlert(req), isFalse);
    expect(isParentDecisionAlert(req), isFalse);
    expect(isGroupedBlockedAlert(req), isFalse);

    // An ordinary blocked-app alert or an Android access request with packageId must not match.
    final plainBlocked = Alert(
      id: 'al-plain',
      childId: 'child-1',
      severity: 'info',
      category: 'app_blocked',
      title: 'App blocked',
      body: 'Blocked',
    );
    expect(isIphoneAccessRequestAlert(plainBlocked), isFalse);

    final androidReq = Alert(
      id: 'al-android-req',
      childId: 'child-1',
      severity: 'warning',
      category: 'app_blocked',
      title: 'Child asked for access',
      body: 'Requested',
      metadata: const {'packageId': 'com.example.game'},
    );
    expect(isIphoneAccessRequestAlert(androidReq), isFalse);
  });

  test('#599 VisibleAlert notification uses localized title with firstStrongIsolate and childFallback',
      () {
    // Mutant: fall through to alertTitleFor('app_blocked') -> notification says "App blocked".
    for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final withName = VisibleAlert.from(
        iphoneRequestAlert(),
        l10n: l10n,
        isEnglish: code == 'en',
      );
      expect(
        withName.title,
        l10n.iphoneAccessRequestTitle(firstStrongIsolate('Maya')),
        reason: code,
      );
      expect(withName.title, isNot(l10n.alertTitleAppBlocked), reason: code);

      // Older rows without bodyParams.childName fall back cleanly to childFallback.
      final withoutName = VisibleAlert.from(
        iphoneRequestAlert(metadata: const {}),
        l10n: l10n,
        isEnglish: code == 'en',
      );
      expect(
        withoutName.title,
        l10n.iphoneAccessRequestTitle(firstStrongIsolate(l10n.childFallback)),
        reason: code,
      );
    }
  });

  testWidgets('#599 alerts list shows localized title instead of "App blocked"', (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final me = Map<String, dynamic>.from(familyMeTwoChildren());
    final alertJson = {
      'id': 'al-iphone-req',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'warning',
      'category': 'app_blocked',
      'title': 'Child asked for access',
      'body': 'Child tapped "Request access" on a shield screen.',
      'metadata': {
        'bodyKey': 'alertBodyIphoneAccessRequest',
        'bodyParams': {'childName': 'Alex'},
      },
      'createdAt': DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 5))
          .toIso8601String(),
      'acknowledged': false,
      'attemptCount': 1,
    };
    final api = FakeApiClient(
      standardRoutes(familyMe: me, alerts: [alertJson], unacked: 1),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AlertsP14Screen(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
      find.text(en.iphoneAccessRequestTitle(firstStrongIsolate('Alex'))),
      findsOneWidget,
    );
    expect(find.text(en.alertTitleAppBlocked), findsNothing);
  });

  testWidgets(
      '#599 detail screen shows localized title/body, Edit rules button navigating to child rules, and no Allow/Keep blocked buttons',
      (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final pushed = <String>[];
    final alert = iphoneRequestAlert();
    final api = FakeApiClient(standardRoutes(alerts: const [], unacked: 0));
    final router = GoRouter(
      initialLocation: '/alerts/al-iphone-req',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
          ),
        ),
        GoRoute(
          path: '/child/:id/rules',
          builder: (_, state) {
            pushed.add(state.uri.toString());
            return const Scaffold(body: Text('RULES_DEST'));
          },
        ),
      ],
    );

    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp.router(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text(en.iphoneAccessRequestTitle(firstStrongIsolate('Alex'))),
      findsOneWidget,
    );
    expect(
      find.text(en.iphoneAccessRequestBody(firstStrongIsolate('Alex'))),
      findsOneWidget,
    );
    // Crucial #599 invariant: Allow and Keep blocked never appear without a packageId (no StateError).
    expect(find.text(en.accessRequestAllow), findsNothing);
    expect(find.text(en.accessRequestKeepBlocked), findsNothing);

    final editRulesBtn = find.byKey(const ValueKey('iphoneAccessRequestEditRulesButton'));
    expect(editRulesBtn, findsOneWidget);
    expect(find.descendant(of: editRulesBtn, matching: find.text(en.editRules)), findsOneWidget);

    await tester.tap(editRulesBtn);
    await tester.pumpAndSettle();
    expect(pushed, ['/child/child-1/rules']);
    expect(find.text('RULES_DEST'), findsOneWidget);
  });

  testWidgets('#599 guardian without rules permission does not see Edit rules button',
      (tester) async {
    final me = Map<String, dynamic>.from(familyMeTwoChildren());
    me['parent'] = {
      ...(me['parent'] as Map<String, dynamic>),
      'role': 'guardian',
      'permissions': ['alerts'],
    };
    final alert = iphoneRequestAlert();
    final api = FakeApiClient(
      standardRoutes(familyMe: me, alerts: const [], unacked: 0),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AlertDetailScreen(alertId: alert.id, initialAlert: alert),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('iphoneAccessRequestEditRulesButton')), findsNothing);
  });
}

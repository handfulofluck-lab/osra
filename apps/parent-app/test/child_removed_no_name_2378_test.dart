import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// ADR-0097 (#2378): "Child removed" says who removed a child, never which one. Set `OSRA_FRAME_DIR` for the pictures.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Map<String, dynamic> alertJson({
    String bodyKey = 'alertBodyChildDeletedNoName',
    Map<String, dynamic> bodyParams = const {'who': 'Nadia'},
  }) =>
      {
        'id': 'al-del-1',
        'childId': null,
        'severity': 'warning',
        'category': 'child_deleted',
        'title': 'Child removed',
        'body': 'SERVER ENGLISH BODY',
        'createdAt': '2026-12-26T06:00:00.000Z',
        'acknowledged': false,
        'metadata': {'bodyKey': bodyKey, 'bodyParams': bodyParams},
      };

  Future<void> pump(WidgetTester tester, Widget screen, Locale locale, Size size, double scale) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {
            'items': [alertJson()],
            'meta': {'total': 1, 'page': 1, 'limit': 20},
          },
      'GET /v1/access-requests': (_) => {'requests': []},
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p14AlertsEnabledProvider.overrideWithValue(true),
        ],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            home: screen,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final locale in AppLocalizations.supportedLocales) {
    final lang = locale.languageCode;
    final l10n = lookupAppLocalizations(locale);
    for (final (label, size, scale) in const [
      ('390', Size(390, 844), 1.0),
      ('320-200', Size(320, 568), 2.0),
    ]) {
      // Mutants: drop the case or leave out the parent's name -> no sentence, or the server's English.
      testWidgets('the alert names the parent and no child, $lang $label', (tester) async {
        await pump(tester, const AlertsP14Screen(liveRefreshInterval: Duration.zero), locale, size, scale);
        expect(find.text(l10n.alertCategoryChildDeleted), findsOneWidget);
        await maybeCaptureFrame(tester, 'child-removed-row-$lang-$label.png');

        final alert = Alert.fromJson(alertJson());
        await pump(tester, AlertDetailScreen(alertId: alert.id, initialAlert: alert), locale, size, scale);
        expect(find.text(l10n.alertCategoryChildDeleted), findsOneWidget);
        expect(find.text(l10n.alertBodyChildDeletedNoName('\u2068Nadia\u2069')), findsOneWidget);
        expect(find.textContaining('SERVER'), findsNothing);
        await maybeCaptureFrame(tester, 'child-removed-detail-$lang-$label.png');
        expect(tester.takeException(), isNull);
      });
    }

    // An app without this key shows the server's English sentence, not a gap. Mutant: drop the key from the
    // fail-closed list -> a parent who reads another language gets English when the name is missing.
    test('an unknown key shows the English sentence, a missing name follows the rule of the other alerts, $lang', () {
      String bodyOf(Map<String, dynamic> json) =>
          formatGeneralAlertBody(Alert.fromJson(json), l10n: l10n, localeName: lang);
      expect(bodyOf(alertJson(bodyKey: 'alertBodyFromALaterVersion')), 'SERVER ENGLISH BODY');
      expect(bodyOf(alertJson(bodyParams: const {})), lang == 'en' ? 'SERVER ENGLISH BODY' : isEmpty);
    });
  }
}

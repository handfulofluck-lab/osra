import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/social/chat_identity_uncertainty.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

const _markerKey = ValueKey('chat-name-uncertain');

Map<String, dynamic> _alertJson(bool uncertain) => {
      'id': 'social-uncertain',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'warning',
      'category': 'social_concern',
      'title': 'Social concern in WhatsApp',
      'body': 'A message needs attention',
      'metadata': {
        'app': 'whatsapp',
        'contact': 'Saved Peer',
        if (uncertain) 'contactUncertain': true,
      },
      'createdAt': '2026-11-29T12:00:00Z',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpSurface(
    WidgetTester tester,
    String surface,
    Locale locale,
    bool dark,
    bool narrow,
  ) async {
    tester.view.physicalSize = narrow ? const Size(320, 1000) : const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final json = _alertJson(true);
    final alert = Alert.fromJson(json);
    final api = FakeApiClient(standardRoutes(alerts: [json]));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: localizedTestApp(
            switch (surface) {
              'detail' => AlertDetailScreen(alertId: alert.id, initialAlert: alert),
              _ => Scaffold(body: SingleChildScrollView(child: AlertTile(alert: alert))),
            },
            locale: locale,
            textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (surface == 'sheet') {
      await tester.tap(find.byKey(_markerKey));
      await tester.pumpAndSettle();
    }

    final context = tester.element(find.byKey(_markerKey));
    final l10n = AppLocalizations.of(context);
    expect(find.byKey(_markerKey), findsOneWidget);
    expect(find.text(l10n.chatNameUncertainTitle), surface == 'sheet' ? findsOneWidget : findsNothing);
    if (surface == 'sheet') {
      expect(find.byType(BottomSheet), findsOneWidget);
      final sheetContext = tester.element(find.byType(ChatIdentityUncertaintySheet));
      final bottomSheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
      expect(bottomSheet.backgroundColor, Theme.of(sheetContext).colorScheme.surfaceContainerLow);
      expect(find.text(l10n.chatNameUncertainBody), findsOneWidget);
      expect(find.text(l10n.chatNameUncertainButton), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await maybeCaptureFrame(
      tester,
      'chat-uncertainty-$surface-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}.png',
    );
  }

  for (final surface in ['card', 'detail', 'sheet']) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final dark in [false, true]) {
        for (final narrow in [false, true]) {
          testWidgets(
            '$surface ${locale.languageCode} ${dark ? 'dark' : 'light'} ${narrow ? '320 200%' : '390'}',
            (tester) => pumpSurface(tester, surface, locale, dark, narrow),
          );
        }
      }
    }
  }

  testWidgets('marker opens the approved sheet and keeps a 48px target', (tester) async {
    final json = _alertJson(true);
    final alert = Alert.fromJson(json);
    await tester.pumpWidget(
      localizedTestApp(Scaffold(body: AlertTile(alert: alert))),
    );
    await tester.pump();

    final marker = find.byKey(_markerKey);
    expect(marker, findsOneWidget);
    expect(tester.getSize(marker).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(marker).height, greaterThanOrEqualTo(48));
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    await tester.tap(marker);
    await tester.pumpAndSettle();

    final context = tester.element(marker);
    final l10n = AppLocalizations.of(context);
    expect(find.text(l10n.chatNameUncertainTitle), findsOneWidget);
    expect(find.text(l10n.chatNameUncertainBody), findsOneWidget);
    expect(find.text(l10n.chatNameUncertainButton), findsOneWidget);
  });

  testWidgets('certain contact has no uncertainty marker', (tester) async {
    final alert = Alert.fromJson(_alertJson(false));
    await tester.pumpWidget(localizedTestApp(Scaffold(body: AlertTile(alert: alert))));

    expect(find.byKey(_markerKey), findsNothing);
  });
}

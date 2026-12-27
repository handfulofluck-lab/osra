import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart' show Alert;
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1372: protection started again, but a device that doesn't come back must not look normal. OSRA may have been
/// removed from it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const notice = ValueKey('awaitingRestart-dev-1');
  final en = lookupAppLocalizations(const Locale('en'));

  Map<String, dynamic> me({bool waiting = true, String platform = 'android'}) {
    final base = familyMeTwoChildren(alexPlatform: platform, alexModel: platform == 'ios' ? 'iPhone 13' : 'Pixel 7a');
    return {
      ...base,
      'devices': [
        for (final d in (base['devices'] as List).cast<Map<String, dynamic>>())
          d['id'] == 'dev-1' ? {...d, 'status': 'online', if (waiting) 'awaitingRestart': true} : d,
      ],
    };
  }

  Future<void> pump(WidgetTester tester, Widget screen, Map<String, dynamic> family,
      {Locale locale = const Locale('en'), double textScale = 1, bool dark = false}) async {
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/family/me': (_) => family});
    tester.view.physicalSize = Size(textScale == 1 ? 400 : 320, 1800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: screen,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  final screens = <String, Widget Function()>{
    'Home': () => const DashboardScreen(),
    'the new Home': () => const HomeP07Screen(),
    'the child page': () => const ChildDetailScreen(childId: 'child-1'),
  };

  // Mutants: leave the notice out; keep "Online" next to it; show it for a device that came back.
  for (final MapEntry(key: name, value: screen) in screens.entries) {
    testWidgets('$name: the device is shown as not protected, and not as online', (tester) async {
      await pump(tester, screen(), me());
      expect(find.byKey(notice), findsOneWidget);
      expect(find.text(en.awaitingRestartDevice), findsOneWidget);
      if (name == 'the child page') expect(find.textContaining(en.statusOnline), findsNothing);
      expect(find.byKey(const ValueKey('homeChildState-child-1')), findsNothing);
      expect(find.byKey(const ValueKey('homeOfflinePill-dev-1')), findsNothing);
    });
    testWidgets('$name: no notice once the device is back', (tester) async {
      await pump(tester, screen(), me(waiting: false));
      expect(find.byKey(notice), findsNothing);
    });
  }

  testWidgets('an iPhone names Screen Time', (tester) async {
    await pump(tester, const HomeP07Screen(), me(platform: 'ios'));
    expect(find.text(en.awaitingRestartIphone), findsOneWidget);
  });

  // Mutant: "This phone is protected", from the report before the end.
  testWidgets('Permissions does not repeat the old report', (tester) async {
    await pump(tester, const PermissionsScreen(), me());
    expect(find.byKey(notice), findsOneWidget);
    expect(find.text(en.phoneSetupProtected), findsNothing);
  });

  for (final (locale, dark, platform) in [
    (const Locale('en'), false, 'ios'),
    (const Locale('ar'), false, 'ios'),
    (const Locale('ar'), true, 'android'),
  ]) {
    final name = '${locale.languageCode}-$platform${dark ? '-dark' : ''}';
    for (final (label, screen) in [('home', const HomeP07Screen()), ('child', const ChildDetailScreen(childId: 'child-1'))]) {
      testWidgets('frame $label $name 320 px 200%', (tester) async {
        await pump(tester, screen, me(platform: platform), locale: locale, textScale: 2, dark: dark);
        expect(find.byKey(notice), findsOneWidget);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '1372-restart-$label-$name-320-200.png');
      });
    }
  }

  test('the alert "on again" names the child in every language', () {
    final alert = Alert.fromJson({
      'id': 'a1', 'childId': 'c1', 'severity': 'info', 'category': 'tamper',
      'title': 'OSRA protection is on again', 'body': 'server text', 'acknowledged': false,
      'createdAt': '2026-12-24T00:00:00.000Z',
      'metadata': {'type': 'protection_on_again', 'bodyKey': 'alertBodyProtectionOnAgain', 'bodyParams': {'child': 'Layla'}},
    });
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      expect(formatGeneralAlertBody(alert, l10n: l10n, localeName: locale.languageCode), contains('Layla'), reason: '$locale');
      expect(l10n.alertTitleFor('tamper', '', isEnglish: false, tamperType: 'protection_on_again'), l10n.alertTitleProtectionOnAgain);
    }
  });
}

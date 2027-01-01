import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/settings/about_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Settings opens About and shows the installed version and build',
      (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.osraparent',
      version: '0.1.0',
      buildNumber: '1500',
      buildSignature: '',
    );
    final router = GoRouter(initialLocation: '/settings', routes: appRoutes);
    addTearDown(router.dispose);
    // #716 added a row to Settings; a tall surface keeps every row of the lazy list built.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
        p22SettingsEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();

    final aboutRow = find.byKey(const ValueKey('settingsRow-about'));
    expect(aboutRow, findsOneWidget);
    await tester.ensureVisible(aboutRow);
    await tester.pumpAndSettle();
    await tester.tap(aboutRow);
    await tester.pumpAndSettle();

    expect(find.text('About this app'), findsWidgets);
    expect(find.byKey(const ValueKey('aboutVersion')), findsOneWidget);
    expect(find.text(ltrIsolate('0.1.0 (1500)')), findsOneWidget);
  });

  testWidgets('About keeps the version and build left-to-right in Arabic', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.osraparent',
      version: '0.1.0',
      buildNumber: '1500',
      buildSignature: '',
    );
    await tester.pumpWidget(localizedTestApp(
      const AboutScreen(),
      locale: const Locale('ar'),
    ));
    await tester.pumpAndSettle();

    final version = tester.widget<Text>(find.byKey(const ValueKey('aboutVersion')));
    expect(version.data, ltrIsolate('0.1.0 (1500)'));
  });

  testWidgets('the empty app-insight sheet clears Android bottom insets',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
        p09AppsEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game').first);
    await tester.pumpAndSettle();

    final placeholder = find.text('No insights for this app yet');
    expect(placeholder, findsOneWidget);
    expect(
      tester.getRect(placeholder).bottom,
      lessThanOrEqualTo(844 - 48),
      reason: 'sheet content must sit above the 48 logical-pixel system inset',
    );
  });
}

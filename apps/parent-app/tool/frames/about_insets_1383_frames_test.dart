import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/settings/about_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/fake_api_client.dart';
import '../../test/frame_capture.dart';
import '../../test/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.parent',
      version: '0.1.0',
      buildNumber: '1500',
      buildSignature: '',
    );
  });

  Future<void> configureFrame(
    WidgetTester tester, {
    required bool narrow,
    bool bottomInset = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = narrow ? const Size(320, 568) : const Size(390, 844);
    if (bottomInset) tester.view.padding = const FakeViewPadding(bottom: 48);
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
  }

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final dark in [false, true]) {
      for (final narrow in [false, true]) {
        final suffix = '${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';

        testWidgets('About $suffix', (tester) async {
          await configureFrame(tester, narrow: narrow);
          await tester.pumpWidget(localizedTestApp(
            const RepaintBoundary(key: ValueKey('frameRoot'), child: AboutScreen()),
            locale: locale,
            textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          ));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('aboutVersion')), findsOneWidget);
          expect(find.text(ltrIsolate('0.1.0 (1500)')), findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'about-$suffix.png');
        });

        testWidgets('empty insight sheet $suffix', (tester) async {
          await configureFrame(tester, narrow: narrow, bottomInset: true);
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
              p09AppsEnabledProvider.overrideWithValue(true),
            ],
            child: RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: localizedTestApp(
                const ChildDetailScreen(childId: 'child-1'),
                locale: locale,
                textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
                theme: withFrameFonts(AppTheme.light),
                darkTheme: withFrameFonts(AppTheme.dark),
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              ),
            ),
          ));
          await tester.pumpAndSettle();
          await tester.tap(find.text(locale.languageCode == 'ar' ? 'التطبيقات' : 'Apps'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Game').first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Game').first);
          await tester.pumpAndSettle();
          expect(find.text(locale.languageCode == 'ar' ? 'لا توجد رؤى لهذا التطبيق بعد' : 'No insights for this app yet'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'insight-empty-$suffix.png');
        });
      }
    }
  }
}

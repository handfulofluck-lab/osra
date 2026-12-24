import 'dart:io';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

Future<void> _loadFontsWithArabicFallback() async {
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) {
      final loader = FontLoader('NotoNaskhArabic');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
      return;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFontsWithArabicFallback);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpAndCapture(
    WidgetTester tester, {
    required Locale locale,
    required bool dark,
    required bool compact,
    required bool keyboardUp,
    required String filename,
  }) async {
    final isAr = locale.languageCode == 'ar';
    tester.view.physicalSize =
        compact ? const Size(320, 568) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 3.1 : 1.0;
    tester.view.viewInsets = keyboardUp
        ? const FakeViewPadding(bottom: 220)
        : FakeViewPadding.zero;
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final base = familyMeTwoChildren();
    final parent = Map<String, dynamic>.from(base['parent'] as Map);
    parent['mfaEnabled'] = true;
    final family = {...base, 'parent': parent};
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family,
      'DELETE /v1/devices/dev-1': (_) =>
          const FakeHttpError(401, {'error': 'reauth_failed'}),
    });

    final light = withFrameFonts(AppTheme.light);
    final darkTheme = withFrameFonts(AppTheme.dark);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: localizedTestApp(
            const ChildDetailScreen(childId: 'child-1'),
            locale: locale,
            theme: light,
            darkTheme: darkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
    await tester.ensureVisible(menuFinder);
    await tester.pumpAndSettle();
    await tester.tap(menuFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text(isAr ? 'إزالة الجهاز' : 'Remove device'));
    await tester.pumpAndSettle();

    if (compact) {
      expect(find.byKey(const ValueKey('removeDeviceFullScreen')),
          findsOneWidget);
    } else {
      expect(find.byType(AlertDialog), findsOneWidget);
    }

    if (keyboardUp) {
      final passwordFinder =
          find.byKey(const ValueKey('removeDevicePasswordField'));
      final codeFinder = find.byKey(const ValueKey('removeDeviceCodeField'));
      final submitFinder =
          find.byKey(const ValueKey('removeDeviceConfirmButton'));
      await tester.ensureVisible(passwordFinder);
      await tester.pumpAndSettle();
      await tester.enterText(passwordFinder, 'WrongPass!');
      await tester.pump();
      await tester.ensureVisible(codeFinder);
      await tester.pumpAndSettle();
      await tester.tap(codeFinder);
      await tester.pump();
      await tester.enterText(codeFinder, '000000');
      await tester.pump();
      await tester.ensureVisible(submitFinder);
      await tester.pumpAndSettle();
      await tester.tap(submitFinder);
      await tester.pumpAndSettle();
      final errorFinder = find.byKey(const ValueKey('removeDeviceError'));
      expect(errorFinder, findsOneWidget);
      final codeRect = tester.getRect(codeFinder);
      final errorRect = tester.getRect(errorFinder);
      const visibleBottom = 568.0 - 220.0;
      expect(codeRect.top, greaterThanOrEqualTo(0.0));
      expect(codeRect.bottom, lessThanOrEqualTo(visibleBottom));
      expect(errorRect.top, greaterThanOrEqualTo(codeRect.bottom - 1.0));
      expect(errorRect.top, lessThan(visibleBottom));
    }

    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    for (final dark in const [false, true]) {
      final mode = dark ? 'dark' : 'light';
      testWidgets('frame $lang $mode normal (390x844 @ 1.0x)', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          dark: dark,
          compact: false,
          keyboardUp: false,
          filename: 'remove_device_${lang}_${mode}_normal.png',
        );
      });
      testWidgets('frame $lang $mode small opening (320x568 @ 3.1x)',
          (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          dark: dark,
          compact: true,
          keyboardUp: false,
          filename: 'remove_device_${lang}_${mode}_small.png',
        );
      });
      testWidgets('frame $lang $mode small keyboard-up (320x568 @ 3.1x)',
          (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          dark: dark,
          compact: true,
          keyboardUp: true,
          filename: 'remove_device_${lang}_${mode}_small_kb.png',
        );
      });
    }
  }
}

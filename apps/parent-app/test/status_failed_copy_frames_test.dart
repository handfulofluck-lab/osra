import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/command_history_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Calm-tone `statusFailed` copy verification & 320 dp / 200% review frames
/// (Arabic Bureau 7665108845 + Claude UI/UX 7666172416).
///
/// Mutants:
/// - Revert Arabic `statusFailed` to «فشل على الجهاز» -> fails Arabic Bureau assertion.
/// - Revert EN/FR/ID/MS/TR/UR `statusFailed` to harsh "Failed/Échec/Gagal/başarısız/ناکام" -> fails locale table test.
/// - Overflow or clip the history row at 320x568 @ 2.0x in EN/AR -> fails frame test.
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

  test('statusFailed uses calm house wording across all 7 shipped locales', () {
    expect(lookupAppLocalizations(const Locale('en')).statusFailed, "Couldn't run on device");
    expect(lookupAppLocalizations(const Locale('ar')).statusFailed, 'تعذّر التنفيذ على الجهاز');
    expect(lookupAppLocalizations(const Locale('fr')).statusFailed, 'Non exécuté sur l’appareil');
    expect(lookupAppLocalizations(const Locale('id')).statusFailed, 'Tidak dapat dijalankan di perangkat');
    expect(lookupAppLocalizations(const Locale('ms')).statusFailed, 'Tidak dapat dijalankan pada peranti');
    expect(lookupAppLocalizations(const Locale('tr')).statusFailed, 'Cihazda uygulanamadı');
    expect(lookupAppLocalizations(const Locale('ur')).statusFailed, 'ڈیوائس پر عمل نہیں ہو سکا');
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    testWidgets(
      'CommandHistoryScreen renders calm statusFailed at 320x568 @ 2.0x without overflow ($lang)',
      (tester) async {
        final now = DateTime.utc(2026, 12, 13, 12, 0);
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/devices/dev-1/commands/history': (_) => {
                'items': [
                  commandJson(
                    'cmd-failed-1',
                    'lock',
                    'failed',
                    now.subtract(const Duration(minutes: 2)),
                    deliveredAt: now.subtract(const Duration(minutes: 2)),
                    ackedAt: now.subtract(const Duration(minutes: 1)),
                  ),
                  commandJson(
                    'cmd-acked-2',
                    'pause_internet',
                    'acked',
                    now.subtract(const Duration(minutes: 10)),
                    deliveredAt: now.subtract(const Duration(minutes: 10)),
                    ackedAt: now.subtract(const Duration(minutes: 9)),
                  ),
                ],
              },
        });

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              locale: locale,
              theme: withFrameFonts(AppTheme.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                ),
                child: Directionality(
                  textDirection: locale.languageCode == 'ar'
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  child: RepaintBoundary(
                    key: const ValueKey('frameRoot'),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
              home: const CommandHistoryScreen(childId: 'child-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final expected = lookupAppLocalizations(locale).statusFailed;
        expect(find.textContaining(expected), findsOneWidget);
        await maybeCaptureFrame(tester, 'status-failed-history-$lang-320-200.png');
        expect(tester.takeException(), isNull);
      },
    );
  }
}

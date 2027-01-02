import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/command_history_screen.dart';
import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Parent-app display for commands replaced by a newer command (#2694) and
/// commands already in effect (`already_applied` with `acked`).
///
/// Mutants:
/// - Remove `superseded_by_newer_command` from `DeviceCommand.isReplacedByNewerCommand`:
///   history renders "Couldn't run on device" + red "Couldn't send the command..." -> tests fail.
/// - Leave `refusalReason` non-null for `superseded_by_newer_command`:
///   red error line renders under the replaced command -> tests fail.
/// - Use error colour/icon instead of `onSurfaceVariant`/`Icons.sync_alt`:
///   icon and colour assertions fail.
/// - Treat `already_applied` on an `acked` command as a refusal:
///   confirmed status / green icon / zero-refusal assertions fail.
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

  test('commandReplacedByNewer matches approved Bureau wording in all 7 locales', () {
    expect(lookupAppLocalizations(const Locale('en')).commandReplacedByNewer, 'Replaced by a newer command');
    expect(lookupAppLocalizations(const Locale('ar')).commandReplacedByNewer, 'استُبدل بأمر أحدث');
    expect(lookupAppLocalizations(const Locale('fr')).commandReplacedByNewer, 'Remplacée par une commande plus récente');
    expect(lookupAppLocalizations(const Locale('id')).commandReplacedByNewer, 'Digantikan oleh perintah yang lebih baru');
    expect(lookupAppLocalizations(const Locale('ms')).commandReplacedByNewer, 'Digantikan dengan perintah yang lebih baharu');
    expect(lookupAppLocalizations(const Locale('tr')).commandReplacedByNewer, 'Daha yeni bir komutla değiştirildi');
    expect(lookupAppLocalizations(const Locale('ur')).commandReplacedByNewer, 'نئی کمانڈ نے اس کی جگہ لے لی');
  });

  test('DeviceCommand classifies replaced commands neutrally and keeps real refusals and already_applied', () {
    final now = DateTime.utc(2027, 1, 2, 12, 0);
    final replacedByDevice = DeviceCommand.fromJson(commandJson(
      'cmd-1',
      'lock',
      'failed',
      now,
      result: const {'reason': 'superseded_by_newer_command'},
    ));
    expect(replacedByDevice.isReplacedByNewerCommand, isTrue);
    expect(replacedByDevice.refusalReason, isNull);
    expect(commandIcon(replacedByDevice), Icons.sync_alt);

    final replacedByServer = DeviceCommand.fromJson(commandJson(
      'cmd-2',
      'unlock',
      'expired',
      now,
      result: const {'reason': 'superseded'},
    ));
    expect(replacedByServer.isReplacedByNewerCommand, isTrue);
    expect(replacedByServer.refusalReason, isNull);
    expect(commandIcon(replacedByServer), Icons.sync_alt);

    final alreadyApplied = DeviceCommand.fromJson(commandJson(
      'cmd-3',
      'lock',
      'acked',
      now,
      deliveredAt: now,
      ackedAt: now,
      result: const {'reason': 'already_applied'},
    ));
    expect(alreadyApplied.isReplacedByNewerCommand, isFalse);
    expect(alreadyApplied.isAcked, isTrue);
    expect(alreadyApplied.refusalReason, isNull);
    expect(commandIcon(alreadyApplied), Icons.check_circle);

    final realRefusal = DeviceCommand.fromJson(commandJson(
      'cmd-4',
      'lock',
      'failed',
      now,
      result: const {'reason': 'lock_screen_unavailable'},
    ));
    expect(realRefusal.isReplacedByNewerCommand, isFalse);
    expect(realRefusal.refusalReason, 'lock_screen_unavailable');
    expect(commandIcon(realRefusal), Icons.error);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    testWidgets(
      'CommandHistoryScreen shows neutral replaced status (no red line) and confirmed already_applied at 320x568 @ 2.0x ($lang)',
      (tester) async {
        final now = DateTime.utc(2027, 1, 2, 12, 0);
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/devices/dev-1/commands/history': (_) => {
                'items': [
                  commandJson(
                    'cmd-already',
                    'lock',
                    'acked',
                    now.subtract(const Duration(minutes: 1)),
                    deliveredAt: now.subtract(const Duration(minutes: 1)),
                    ackedAt: now.subtract(const Duration(minutes: 1)),
                    result: const {'reason': 'already_applied'},
                  ),
                  commandJson(
                    'cmd-replaced',
                    'lock',
                    'failed',
                    now.subtract(const Duration(minutes: 3)),
                    deliveredAt: now.subtract(const Duration(minutes: 3)),
                    ackedAt: now.subtract(const Duration(minutes: 2)),
                    result: const {'reason': 'superseded_by_newer_command'},
                  ),
                  commandJson(
                    'cmd-server-replaced',
                    'pause_internet',
                    'expired',
                    now.subtract(const Duration(minutes: 8)),
                    result: const {'reason': 'superseded'},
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

        final ctx = tester.element(find.byType(CommandHistoryScreen));
        final l10n = lookupAppLocalizations(locale);
        final tokens = ctx.tokens;

        expect(find.text(l10n.commandReplacedByNewer), findsNWidgets(2));
        expect(find.text(l10n.commandStatus('acked')), findsOneWidget);
        expect(find.text(l10n.statusFailed), findsNothing);
        expect(find.text(l10n.commandFailed), findsNothing);

        final replacedIcons = tester.widgetList<Icon>(find.byIcon(Icons.sync_alt)).toList();
        expect(replacedIcons, hasLength(2));
        for (final icon in replacedIcons) {
          expect(icon.color, tokens.onSurfaceVariant);
        }
        final okIcon = tester.widget<Icon>(find.byIcon(Icons.check_circle));
        expect(okIcon.color, tokens.ok);

        await maybeCaptureFrame(tester, 'superseded-command-history-$lang-320-200.png');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ChildDetailScreen delivery summary shows neutral replaced status and no red refusal line', (tester) async {
    final now = DateTime.utc(2027, 1, 2, 12, 0);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/commands/history': (_) => {
            'items': [
              commandJson(
                'cmd-replaced',
                'lock',
                'failed',
                now.subtract(const Duration(minutes: 2)),
                result: const {'reason': 'superseded_by_newer_command'},
              ),
            ],
          },
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ChildDetailScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.textContaining(l10n.commandReplacedByNewer), findsOneWidget);
    expect(find.text(l10n.statusFailed), findsNothing);
    expect(find.text(l10n.commandFailed), findsNothing);
  });
}

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/permission_errors.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

DioException _refusal(String code, {int status = 428}) {
  final options = RequestOptions(path: '/v1/devices/pair');
  return DioException(
    requestOptions: options,
    response: Response(requestOptions: options, statusCode: status, data: {'error': code}),
    type: DioExceptionType.badResponse,
  );
}

/// #1372: a child the server keeps closed gets a neutral sentence, never "give consent again".
void main() {
  // The card exists only in builds that go with OSRA Kids Full.
  setUp(() => debugFullChildHelp = true);
  tearDown(() => debugFullChildHelp = false);

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('maps the two closed reasons in every language and nothing else', () async {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = await AppLocalizations.delegate.load(locale);
      expect(consentWriteError(l10n, _refusal('not_yet_available')), l10n.childNotAvailableYet);
      expect(consentWriteError(l10n, _refusal('monitoring_ended')), l10n.childNoLongerAvailable);
      expect(consentWriteError(l10n, _refusal('parental_consent_required')), l10n.readErrorConsentMissing);
      expect(childNotAvailableText(l10n, _refusal('parental_consent_required')), isNull);
      expect(childNotAvailableText(l10n, _refusal('not_yet_available', status: 500)), isNull);
    }
  });

  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  final screens = <String, Widget Function()>{
    'P-05': () => const PairP05Screen(childId: 'child-1'),
    'QR': () => const PairingQrScreen(childId: 'child-1'),
  };
  Future<void> open(WidgetTester tester, Widget screen, String code, {Locale locale = const Locale('en')}) async {
    final routes = standardRoutes();
    routes['POST /v1/devices/pair'] = (_) => FakeHttpError(428, {'error': code});
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(FakeApiClient(routes))],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen)),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await flushFakeHttp(tester);
  }

  for (final entry in screens.entries) {
    // Mutants: bring the retry button back; draw the sentence in red; let Back do nothing.
    for (final code in ['not_yet_available', 'monitoring_ended']) {
      testWidgets('${entry.key} says $code plainly, with Back and no retry', (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await open(tester, entry.value(), code);
        final sentence = find.text(code == 'monitoring_ended' ? l10n.childNoLongerAvailable : l10n.childNotAvailableYet);
        expect(sentence, findsOneWidget);
        final context = tester.element(sentence);
        expect(tester.widget<Text>(sentence).style?.color, context.tokens.onSurface);
        expect(find.text(l10n.pairConsentError), findsNothing);
        // Mutant: keep telling the parent to install and scan.
        for (final step in [l10n.pairP05SubtitleGeneric, l10n.scanQr, l10n.typeSixDigit]) {
          expect(find.text(step), findsNothing);
        }
        expect(find.byType(PlayProtectUpdateCard), findsNothing);
        expect(find.byKey(const ValueKey('p05RetryButton')), findsNothing);
        expect(find.text(l10n.tryAgain), findsNothing);
        await tester.tap(find.byKey(const ValueKey('childNotAvailableBack')));
        await tester.pumpAndSettle();
        expect(find.text('open'), findsOneWidget);
      });
    }

    testWidgets('${entry.key} keeps the retry for a missing consent', (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await open(tester, entry.value(), 'parental_consent_required');
      expect(find.text(l10n.pairConsentError), findsOneWidget);
      expect(find.text(entry.key == 'QR' ? l10n.tryAgain : l10n.pairP05NewCode), findsOneWidget);
      expect(find.byKey(const ValueKey('childNotAvailableBack')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('#1372 frame ${entry.key} ${locale.languageCode} 320 px 200%', (tester) async {
        tester.view.physicalSize = const Size(320, 1000);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        await open(tester, entry.value(), 'not_yet_available', locale: locale);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '1372-closed-${entry.key}-${locale.languageCode}-320-200.png');
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}

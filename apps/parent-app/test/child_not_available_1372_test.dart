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

import 'fake_api_client.dart';
import 'test_app.dart';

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
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('maps the two closed reasons in every language and nothing else', () async {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = await AppLocalizations.delegate.load(locale);
      expect(consentWriteError(l10n, _refusal('not_yet_available')), l10n.homeNotYetAvailable);
      expect(consentWriteError(l10n, _refusal('monitoring_ended')), l10n.phoneSetupStateUnavailable);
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
  for (final entry in screens.entries) {
    testWidgets('${entry.key} shows the neutral sentence, not the consent one', (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final routes = standardRoutes();
      routes['POST /v1/devices/pair'] = (_) => const FakeHttpError(428, {'error': 'not_yet_available'});
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(FakeApiClient(routes))],
        child: localizedTestApp(entry.value()),
      ));
      await flushFakeHttp(tester);
      expect(find.text(l10n.homeNotYetAvailable), findsOneWidget);
      expect(find.text(l10n.pairConsentError), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}

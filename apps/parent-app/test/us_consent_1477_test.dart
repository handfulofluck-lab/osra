import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/plan/plan_screen.dart';
import 'package:familyshield_parent/features/plan/store_billing.dart';
import 'package:familyshield_parent/features/us_consent/us_consent.dart';
import 'package:familyshield_parent/features/us_consent/us_consent_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1477: the parent's consent for a US child under 13. The server and the store are fakes, and the notice is a test text.
const _path = '/v1/family/children/child-1/us-consent';
const _hash = 'aaaa';
const _notice = {
  'title': 'TEST notice',
  'blocks': [
    {'type': 'heading', 'text': 'TEST heading'},
    {'type': 'paragraph', 'text': 'TEST paragraph that is long enough to need more than one line on a small phone.'},
    {
      'type': 'table',
      'columns': ['Information', 'Why', 'How long'],
      'rows': [
        ['TEST information', 'TEST reason', 'TEST period'],
      ],
    },
    {
      'type': 'list',
      'ordered': true,
      'items': ['TEST step one', 'TEST step two'],
    },
  ],
  'tick': 'TEST tick',
  'agree': 'TEST agree',
  'decline': 'TEST decline',
};

class _Store implements StoreBilling {
  @override
  PlanStore get store => PlanStore.googlePlay;
  @override
  Stream<List<StorePurchase>> get purchases => const Stream.empty();
  @override
  Future<List<PlanOffer>> offers() async => const [PlanOffer(period: PlanPeriod.monthly, price: r'$1.23')];
  @override
  Future<bool> buy(PlanOffer offer, {required String accountId}) async => false;
  @override
  Future<void> restore() async {}
  @override
  Future<void> finish(StorePurchase purchase) async {}
  @override
  Future<bool> manage() async => false;
}

/// A server that holds one child: closed until [state] is `complete`.
class _Server {
  _Server({this.state = 'not_started', this.available = true, this.owner = true, this.plan = true});

  String? state;
  bool available;
  bool owner;
  bool plan;
  String? nextPaymentAt;
  Object? agreeAnswer;
  Object? notice = {'notice': _notice, 'noticeHash': _hash};

  Map<String, Object?> get status =>
      {'required': true, 'available': available, 'state': state, if (nextPaymentAt != null) 'nextPaymentAt': nextPaymentAt};

  late final api = FakeApiClient({
    ...standardRoutes(),
    'POST /v1/devices/pair': (request) => state == 'complete'
        ? standardRoutes()['POST /v1/devices/pair']!(request)
        : const FakeHttpError(428, {'error': 'not_yet_available'}),
    'GET $_path': (_) => status,
    'POST $_path': (_) => notice,
    'POST $_path/agree': (_) {
      if (agreeAnswer case final answer?) return answer;
      state = 'waiting_for_payment';
      return status;
    },
    'GET /v1/family/entitlement': (_) => {
          'plan': null, 'status': 'none', 'until': null, 'auto_renews': false, 'source': null, 'manage_on': null,
          if (owner) 'store_account_id': '0123456789abcdef0123456789abcdef',
        },
  });

  Iterable<RecordedRequest> sent(String path) => api.requests.where((r) => r.method == 'POST' && r.path == path);
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<AppLocalizations> _open(WidgetTester tester, _Server server,
    {Widget screen = const PairP05Screen(childId: 'child-1'), Locale locale = const Locale('en')}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(server.api),
      storeBillingProvider.overrideWithValue(_Store()),
      planEnabledProvider.overrideWithValue(server.plan),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: withFrameFonts(AppTheme.light),
      builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
      home: screen,
    ),
  ));
  await _settle(tester);
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  return AppLocalizations.delegate.load(locale);
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(_key(key), 200, scrollable: find.byType(Scrollable).last);
  await tester.tap(_key(key));
  await _settle(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final (name, screen) in [
    ('P-05', const PairP05Screen(childId: 'child-1') as Widget),
    ('QR', const PairingQrScreen(childId: 'child-1')),
  ]) {
    testWidgets('$name leads the owner from the notice to the payment and back to a code', (tester) async {
      final server = _Server();
      final l10n = await _open(tester, server, screen: screen);
      expect(find.text(l10n.usConsentAsk), findsOneWidget);
      expect(find.text(l10n.childNotAvailableYet), findsNothing);
      await _tap(tester, 'usConsentStart');
      for (final part in ['TEST notice', 'TEST heading', 'TEST information', 'TEST step two']) {
        expect(find.text(part, skipOffstage: false), findsOneWidget);
      }

      // Mutant: the button works without the tick.
      await tester.scrollUntilVisible(_key('usConsentAgree'), 200, scrollable: find.byType(Scrollable).last);
      expect(tester.widget<FilledButton>(_key('usConsentAgree')).onPressed, isNull);
      await _tap(tester, 'usConsentTick');
      expect(server.sent('$_path/agree'), isEmpty);
      await _tap(tester, 'usConsentAgree');
      expect(server.sent('$_path/agree').single.body, {'noticeHash': _hash, 'agreed': true});
      expect(find.byType(PlanScreen), findsOneWidget);

      server.state = 'confirming';
      await tester.pageBack();
      await _settle(tester);
      expect(find.text(l10n.usConsentConfirming), findsOneWidget);
      expect(_key('usConsentPay'), findsNothing); // never invites a second payment
      server.state = 'complete';
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(find.text(l10n.usConsentDone), findsOneWidget);
      final codes = server.sent('/v1/devices/pair').length;
      await _tap(tester, 'usConsentPair');
      expect(server.sent('/v1/devices/pair').length, codes + 1);
      expect(find.text(l10n.usConsentAsk), findsNothing);
    });
  }

  // Mutants: offer the step whenever the child is closed; ignore the plan switch; offer it to every parent.
  testWidgets('the neutral sentence stays where the step is off, in a build without the plan too', (tester) async {
    for (final server in [_Server(available: false, state: null), _Server(plan: false)]) {
      final l10n = await _open(tester, server);
      expect(find.text(l10n.childNotAvailableYet), findsOneWidget);
      expect(_key('usConsentStart'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(server.api.requests.any((r) => r.path == _path), server.plan);
    }
  });

  testWidgets('another parent is told that only the owner can consent', (tester) async {
    final l10n = await _open(tester, _Server(owner: false));
    expect(find.text(l10n.usConsentOwnerOnly), findsOneWidget);
    expect(_key('usConsentStart'), findsNothing);
  });

  testWidgets('declining sends nothing and leaves the child closed', (tester) async {
    final server = _Server();
    final l10n = await _open(tester, server);
    await _tap(tester, 'usConsentStart');
    await _tap(tester, 'usConsentDecline');
    expect(server.sent('$_path/agree'), isEmpty);
    expect(find.text(l10n.usConsentAsk), findsOneWidget);
  });

  testWidgets('a changed notice is shown again and has to be ticked again', (tester) async {
    final server = _Server();
    final l10n = await _open(tester, server);
    await _tap(tester, 'usConsentStart');
    await _tap(tester, 'usConsentTick');
    server
      ..agreeAnswer = const FakeHttpError(409, {'error': 'notice_changed'})
      ..notice = {
        'notice': {..._notice, 'title': 'TEST new notice'},
        'noticeHash': 'bbbb',
      };
    await _tap(tester, 'usConsentAgree');
    expect(find.text(l10n.usConsentChanged), findsOneWidget);
    expect(find.text('TEST new notice'), findsOneWidget);
    await tester.scrollUntilVisible(_key('usConsentTick'), 200, scrollable: find.byType(Scrollable).last);
    expect(tester.widget<CheckboxListTile>(_key('usConsentTick')).value, isFalse);
  });

  for (final (status, code) in [(503, 'notice_email_failed'), (403, 'email_verification_required'), (409, 'consent_step_unavailable')]) {
    testWidgets('$code is said plainly and does not go on to the payment', (tester) async {
      final server = _Server()..agreeAnswer = FakeHttpError(status, {'error': code});
      final l10n = await _open(tester, server);
      await _tap(tester, 'usConsentStart');
      await _tap(tester, 'usConsentTick');
      await _tap(tester, 'usConsentAgree');
      final said = switch (status) {
        503 => l10n.usConsentEmailFailed,
        403 => l10n.usConsentConfirmEmail,
        _ => l10n.childNotAvailableYet,
      };
      expect(find.text(said), findsOneWidget);
      expect(find.byType(PlanScreen), findsNothing);
    });
  }

  testWidgets('a family that already pays is told when, and is not sent to pay', (tester) async {
    final server = _Server(state: 'waiting_for_next_payment')..nextPaymentAt = '2099-01-12T12:00:00.000Z';
    await _open(tester, server);
    await _tap(tester, 'usConsentStart');
    expect(find.textContaining('January 12, 2099'), findsOneWidget);
    expect(_key('usConsentPay'), findsNothing);
    expect(server.sent(_path), isEmpty); // the notice is not opened a second time
  });

  test('a notice with a part missing or unknown is refused, never shown with a gap', () {
    Object? body(Map<String, Object?> over) => {
          'notice': {..._notice, ...over},
          'noticeHash': _hash,
        };
    expect(UsConsentNotice.fromJson(body({})).blocks, hasLength(4));
    for (final broken in <Object?>[
      null,
      {'notice': _notice},
      body({'tick': ''}),
      body({'agree': null}),
      body({
        'blocks': [
          {'type': 'video', 'text': 'x'},
        ],
      }),
      body({
        'blocks': [
          {'type': 'paragraph'},
        ],
      }),
    ]) {
      expect(() => UsConsentNotice.fromJson(broken), throwsA(anything), reason: '$broken');
    }
  });

  // The two hardest cases: large letters on a small phone, and an English notice inside an Arabic app.
  for (final (locale, size, scale) in [
    (const Locale('en'), const Size(390, 1500), 1.0),
    (const Locale('ar'), const Size(390, 1500), 1.0),
    (const Locale('en'), const Size(320, 2600), 2.0),
    (const Locale('ur'), const Size(320, 2600), 2.0),
  ]) {
    testWidgets('#1477 frame ${locale.languageCode} ${size.width.toInt()} px ${scale}x', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      final server = _Server();
      final name = '1477-${locale.languageCode}-${size.width.toInt()}';
      await _open(tester, server, locale: locale);
      await maybeCaptureFrame(tester, '$name-1-ask.png');
      await _tap(tester, 'usConsentStart');
      expect(Directionality.of(tester.element(find.text('TEST heading'))), TextDirection.ltr);
      await maybeCaptureFrame(tester, '$name-2-notice.png');
      await tester.pumpWidget(const SizedBox());
      for (final state in ['waiting_for_payment', 'waiting_for_next_payment', 'confirming', 'complete']) {
        final later = _Server(state: state)..nextPaymentAt = '2099-01-12T12:00:00.000Z';
        await _open(tester, later, locale: locale, screen: const UsConsentScreen(childId: 'child-1'));
        await maybeCaptureFrame(tester, '$name-3-$state.png');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  }
}

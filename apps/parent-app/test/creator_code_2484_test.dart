import 'package:familyshield_parent/features/auth/create_account_screen.dart';
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/plan/plan_screen.dart';
import 'package:familyshield_parent/features/plan/store_billing.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #2484 part 9: a YouTuber's code, at sign-up and on Family plan.
const _offers = [
  PlanOffer(period: PlanPeriod.monthly, price: r'$1.23'),
  PlanOffer(period: PlanPeriod.yearly, price: r'$12.34'),
];

Finder _key(String key) => find.byKey(ValueKey(key));
final _field = _key('creatorCode');
final _save = _key('creatorCodeSave');

Map<String, dynamic> _copy({bool open = true}) => {
      'textVersion': 'signup-v1',
      'purposes': [
        {
          'key': 'terms_privacy',
          'required': true,
          'text': 'I accept the [Terms](https://osratech.com/terms).',
          'textHash': 'sha256-legacy',
          'links': {'terms': 'https://osratech.com/terms', 'privacy': 'https://osratech.com/privacy'},
        },
      ],
      if (open) 'creatorCodeOpen': true,
    };

Map<String, dynamic> _plan({String status = 'none', bool open = true, bool owner = true}) => {
      'plan': null,
      'status': status,
      'until': null,
      'auto_renews': false,
      'source': null,
      'manage_on': status == 'active' ? 'google_play' : null,
      if (owner) 'store_account_id': 'a' * 32,
      if (open) 'creator_code_open': true,
    };

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  Future<FakeApiClient> open(WidgetTester tester, Widget screen, Map<String, FakeRoute> routes,
      {Locale locale = const Locale('en'), Size size = const Size(390, 1300), double text = 1}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final api = FakeApiClient({...standardRoutes(), ...routes});
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        planEnabledProvider.overrideWithValue(true),
        planOffersProvider.overrideWith((ref) async => _offers),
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
    await _flush(tester);
    return api;
  }

  AppLocalizations l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(Scaffold).first));
  Iterable<RecordedRequest> posts(FakeApiClient api, String path) =>
      api.requests.where((r) => r.method == 'POST' && r.path == path);

  group('sign-up', () {
    Future<FakeApiClient> form(WidgetTester tester, {bool codes = true, FakeRoute? answer}) => open(
          tester,
          const CreateAccountScreen(),
          {
            'GET /v1/consent-copy': (_) => _copy(open: codes),
            'POST /v1/auth/register': answer ?? (_) => {'accepted': true},
          },
        );

    Future<void> fillAndSend(WidgetTester tester, {String? code}) async {
      final t = l10n(tester);
      await tester.enterText(find.widgetWithText(TextField, t.yourNameLabel), 'Test Parent');
      await tester.enterText(find.widgetWithText(TextField, t.emailLabel), 'p@example.com');
      await tester.enterText(find.widgetWithText(TextField, t.passwordLabel), 'made-up words here');
      await tester.enterText(find.widgetWithText(TextField, t.familyNameLabel), 'Test');
      if (code != null) await tester.enterText(_field, code);
      if (tester.widget<Checkbox>(find.byType(Checkbox).first).value != true) await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      await tester.tap(_key('createAccountButton'));
      await _flush(tester);
    }

    // Mutants: show the field whatever the server says; never send the code; send an empty one.
    testWidgets('asks only while we have codes, and sends what was typed, or nothing', (tester) async {
      var api = await form(tester, codes: false);
      expect(_field, findsNothing);

      api = await form(tester);
      expect(find.text(l10n(tester).creatorCodeHint), findsOneWidget);
      await fillAndSend(tester, code: ' osra 1 ');
      expect((posts(api, '/v1/auth/register').single.data as Map)['creatorCode'], 'osra 1');

      api = await form(tester);
      await fillAndSend(tester);
      expect((posts(api, '/v1/auth/register').single.data as Map).containsKey('creatorCode'), isFalse);
    });

    // Mutants: show the general form error; keep the message while the parent corrects the code.
    testWidgets('says at the field that a code is unknown, and goes on without it', (tester) async {
      final api = await form(tester, answer: (r) => (r.data as Map).containsKey('creatorCode')
          ? const FakeHttpError(400, {'error': 'unknown_code'})
          : {'accepted': true});
      await fillAndSend(tester, code: 'NOPE');
      final t = l10n(tester);
      expect(tester.widget<TextField>(_field).decoration!.errorText, t.creatorCodeUnknown);
      expect(find.text(t.authFieldsInvalid), findsNothing);
      await fillAndSend(tester, code: '');
      expect(find.text(t.creatorCodeUnknown), findsNothing);
      expect(posts(api, '/v1/auth/register'), hasLength(2));
    });
  });

  group('Family plan', () {
    Future<FakeApiClient> plan(WidgetTester tester, Map<String, dynamic> plan, {FakeRoute? answer}) => open(
          tester,
          const PlanScreen(),
          {'GET /v1/family/entitlement': (_) => plan, 'POST /v1/family/creator-code': answer ?? (_) => null},
        );

    // Mutants: leave out the server's word; leave out who can buy.
    testWidgets('asks the owner who can subscribe, while no code is saved', (tester) async {
      for (final (state, shown) in [
        (_plan(), true),
        (_plan(status: 'ended'), true),
        (_plan(open: false), false),
        (_plan(status: 'active'), false),
        (_plan(owner: false), false),
      ]) {
        await plan(tester, state);
        expect(_field, shown ? findsOneWidget : findsNothing, reason: '$state');
      }
    });

    testWidgets('saves it once, and says so in place of the field', (tester) async {
      final api = await plan(tester, _plan());
      expect(tester.widget<OutlinedButton>(_save).onPressed, isNull);
      await tester.enterText(_field, 'osra1 ');
      await tester.pump();
      await tester.tap(_save);
      await _flush(tester);
      expect(posts(api, '/v1/family/creator-code').single.data, {'code': 'osra1'});
      expect(find.text(l10n(tester).creatorCodeSaved), findsOneWidget);
      expect(_field, findsNothing);
    });

    // Mutant: take every refusal for a lost connection.
    testWidgets('says what is wrong, and lets the parent try again', (tester) async {
      Object? next = const FakeHttpError(400, {'error': 'unknown_code'});
      await plan(tester, _plan(), answer: (_) => next);
      var n = 0;
      Future<void> send() async {
        await tester.enterText(_field, 'osra${++n}');
        await tester.pump();
        expect(tester.widget<TextField>(_field).decoration!.errorText, isNull);
        await tester.tap(_save);
        await _flush(tester);
      }

      final t = l10n(tester);
      await send();
      expect(find.text(t.creatorCodeUnknown), findsOneWidget);
      next = FakeNetworkError();
      await send();
      expect(find.text(t.creatorCodeUnknown), findsNothing);
      expect(tester.widget<TextField>(_field).decoration!.errorText, isNotNull);
      next = const FakeHttpError(409, {'error': 'code_already_used'});
      await send();
      expect(find.text(t.creatorCodeUsed), findsOneWidget);
      expect(_field, findsNothing);
    });
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('both fit a small phone with large text in $locale', (tester) async {
      for (final (screen, routes) in <(Widget, Map<String, FakeRoute>)>[
        (const CreateAccountScreen(), {'GET /v1/consent-copy': (_) => _copy()}),
        (const PlanScreen(), {'GET /v1/family/entitlement': (_) => _plan()}),
      ]) {
        await open(tester, screen, routes, locale: locale, size: const Size(320, 3000), text: 2);
        expect(_field, findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('frames $locale', (tester) async {
      final lang = locale.languageCode;
      await open(tester, const CreateAccountScreen(), {'GET /v1/consent-copy': (_) => _copy()}, locale: locale, size: const Size(390, 900));
      await maybeCaptureFrame(tester, 'code-signup-$lang.png');
      await open(tester, const PlanScreen(), {
        'GET /v1/family/entitlement': (_) => _plan(),
        'POST /v1/family/creator-code': (_) => const FakeHttpError(400, {'error': 'unknown_code'}),
      }, locale: locale, size: const Size(390, 900));
      await maybeCaptureFrame(tester, 'code-plan-$lang.png');
      await tester.enterText(_field, 'OSRA9');
      await tester.pump();
      await tester.tap(_save);
      await _flush(tester);
      await maybeCaptureFrame(tester, 'code-unknown-$lang.png');
      expect(tester.takeException(), isNull);
    });
  }
}

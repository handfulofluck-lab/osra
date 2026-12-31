import 'package:familyshield_parent/features/auth/create_account_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/plan/store_billing.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #2484: what a parent reads before the free days start, and what a first device needs once they are over.
/// The offers are a fake, so no row reaches a store.
const _offers = [
  PlanOffer(period: PlanPeriod.monthly, price: r'$1.23'),
  PlanOffer(period: PlanPeriod.yearly, price: r'$12.34'),
];

Finder _key(String key) => find.byKey(ValueKey(key));

Map<String, dynamic> _copy({int? days}) => {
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
      if (days != null) 'freeTrialDays': days,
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

  Future<FakeApiClient> open(
    WidgetTester tester,
    Widget screen, {
    required Map<String, FakeRoute> routes,
    bool planEnabled = true,
    List<PlanOffer> offers = _offers,
    Locale locale = const Locale('en'),
  }) async {
    final api = FakeApiClient({...standardRoutes(), ...routes});
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => screen),
      GoRoute(path: '/settings/plan', builder: (_, __) => const Scaffold(key: ValueKey('planStub'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        planEnabledProvider.overrideWithValue(planEnabled),
        planOffersProvider.overrideWith((ref) async => offers),
      ],
      child: MaterialApp.router(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        routerConfig: router,
      ),
    ));
    await _flush(tester);
    return api;
  }

  group('sign-up', () {
    Future<void> signUp(WidgetTester tester,
        {int? days = 14,
        bool planEnabled = true,
        List<PlanOffer> offers = _offers,
        Locale locale = const Locale('en')}) async {
      await open(tester, const CreateAccountScreen(),
          routes: {'GET /v1/consent-copy': (_) => _copy(days: days)},
          planEnabled: planEnabled,
          offers: offers,
          locale: locale);
    }

    AppLocalizations l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(CreateAccountScreen)));

    // Mutants: move the card below the box; leave out the price; leave out what happens at the end.
    testWidgets('says all of it above the box a parent ticks', (tester) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await signUp(tester);
      final t = l10n(tester);
      expect(find.text(t.trialSignupTitle(14)), findsOneWidget);
      expect(find.text(t.trialSignupStart), findsOneWidget);
      expect(find.text(t.trialSignupEnd), findsOneWidget);
      expect(find.textContaining(r'$1.23'), findsOneWidget);
      expect(find.textContaining(r'$12.34'), findsOneWidget);
      expect(tester.getBottomLeft(_key('freeTrialCard')).dy,
          lessThan(tester.getTopLeft(find.byType(Checkbox).first).dy));
    });

    testWidgets('names the store when it gives no price', (tester) async {
      await signUp(tester, offers: const []);
      expect(_key('freeTrialPrice'), findsOneWidget);
      expect(find.textContaining('shows you the price'), findsOneWidget);
    });

    testWidgets('asks no store for a price in a build that cannot sell', (tester) async {
      await signUp(tester, planEnabled: false);
      expect(_key('freeTrialCard'), findsOneWidget);
      expect(_key('freeTrialPrice'), findsNothing);
    });

    // Mutant: show the card whatever the server says.
    testWidgets('promises nothing while the server gives no free days', (tester) async {
      for (final days in [null, 0, -1]) {
        await signUp(tester, days: days);
        expect(_key('createAccountButton'), findsOneWidget);
        expect(_key('freeTrialCard'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('fits a small phone with large text in $locale', (tester) async {
        tester.view.physicalSize = const Size(320, 2400);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await signUp(tester, locale: locale);
        expect(_key('freeTrialCard'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('frame sign-up $locale', (tester) async {
        tester.view.physicalSize = const Size(390, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await signUp(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'trial-signup-${locale.languageCode}.png');
      });
    }
  });

  final screens = <String, Widget Function()>{
    'P-05': () => const PairP05Screen(childId: 'child-1'),
    'QR': () => const PairingQrScreen(childId: 'child-1'),
  };
  for (final MapEntry(key: name, value: screen) in screens.entries) {
    group('first device on $name', () {
      FakeRoute refuse() => (_) => const FakeHttpError(402, {'error': 'plan_required'});

      // Mutants: call it a connection problem; do not ask again after the plan screen.
      testWidgets('needs a subscription: says so, opens the plan, and asks again after it', (tester) async {
        final api = await open(tester, screen(), routes: {'POST /v1/devices/pair': refuse()});
        final t = await AppLocalizations.delegate.load(const Locale('en'));
        int asked() => api.requests.where((r) => r.path.endsWith('/v1/devices/pair')).length;
        expect(find.text(t.pairNeedsPlan), findsOneWidget);
        expect(find.text(t.errorNoConnection), findsNothing);
        expect(asked(), 1);
        await tester.tap(_key('pairOpenPlan'));
        await tester.pumpAndSettle();
        expect(_key('planStub'), findsOneWidget);
        GoRouter.of(tester.element(_key('planStub'))).pop();
        await tester.pumpAndSettle();
        await _flush(tester);
        expect(asked(), 2);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('in a build that cannot sell there is no button to a screen that is off', (tester) async {
        await open(tester, screen(), routes: {'POST /v1/devices/pair': refuse()}, planEnabled: false);
        expect(_key('childNotAvailableBack'), findsOneWidget);
        expect(_key('pairOpenPlan'), findsNothing);
      });

      testWidgets('any other 402 is not called a missing subscription', (tester) async {
        await open(tester, screen(),
            routes: {'POST /v1/devices/pair': (_) => const FakeHttpError(402, {'error': 'other'})});
        expect(_key('pairOpenPlan'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      for (final locale in const [Locale('en'), Locale('ar')]) {
        testWidgets('frame $locale', (tester) async {
          tester.view.physicalSize = const Size(390, 760);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await open(tester, screen(), routes: {'POST /v1/devices/pair': refuse()}, locale: locale);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'trial-pair-$name-${locale.languageCode}.png');
        });
      }
    });
  }
}

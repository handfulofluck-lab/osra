import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/verify_email_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/settings/ai_learning_screen.dart';
import 'package:familyshield_parent/features/settings/privacy_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';

import 'ai_learning_answer.dart';
import 'fake_api_client.dart';
import 'test_app.dart';

/// #1373: the optional consent to AI model learning (Approval 2). The words are the server's; these rows use the signed
/// ones from its source, so the screen is tested with the real length.
const _oldPath = '/v1/me/consents/ai_improvement';

void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<FakeApiClient> pump(
    WidgetTester tester, {
    required FakeRoute get,
    FakeRoute? post,
    FakeRoute? withdraw,
    FakeRoute? put,
    Map<String, FakeRoute> extraRoutes = const {},
    String start = aiLearningRoute,
    Locale locale = const Locale('en'),
    Size size = const Size(400, 9000),
    double textScale = 1,
  }) async {
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/privacy': (_) => {'retention': {'alertDays': 365}},
      'GET $aiLearningPath': get,
      'POST $aiLearningPath': post ?? (_) => {'state': 'ok'},
      'POST $aiLearningWithdrawPath': withdraw ?? (_) => {'state': 'withdrawn'},
      'PUT $_oldPath': put ?? (_) => {'granted': false},
      ...extraRoutes,
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: start, routes: [
      GoRoute(path: '/', builder: (_, __) => const Scaffold(body: Text('home'))),
      GoRoute(path: '/settings/privacy', builder: (_, __) => const PrivacyScreen()),
      GoRoute(path: '/setup/done', builder: (_, __) => const SetupDoneScreen(liveRefreshInterval: Duration.zero)),
      GoRoute(
        path: aiLearningRoute,
        builder: (_, s) => AiLearningScreen(fromSetup: s.uri.queryParameters['from'] == 'setup'),
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(client)],
      child: MaterialApp.router(
        routerConfig: router,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return client;
  }

  final consent = find.byKey(const ValueKey('aiLearningConsent'));
  final decline = find.byKey(const ValueKey('aiLearningDecline'));
  final turnOff = find.byKey(const ValueKey('aiLearningTurnOff'));
  final box = find.byKey(const ValueKey('aiLearningCheckbox'));
  final row = find.byKey(const ValueKey('privacyAiLearning'));

  testWidgets('shows every signed part word for word, with the box unticked and equal buttons', (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer());
    for (final key in aiLearningKeys) {
      expect(find.text(aiLearningSigned(key)), findsOneWidget, reason: key);
    }
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);
    expect(tester.widget(consent).runtimeType, tester.widget(decline).runtimeType);
    expect(tester.getSize(consent).width, tester.getSize(decline).width);
    expect(tester.widget<OutlinedButton>(consent).style, tester.widget<OutlinedButton>(decline).style);
    expect(tester.widget<OutlinedButton>(consent).enabled, isTrue);
    expect(tester.widget<OutlinedButton>(decline).enabled, isTrue);
  });

  // Mutant: omit `revision` on consent, letting a stale yes race past withdrawal (server refuses with 409).
  testWidgets('a yes needs the tick, and names the text and revision it was given to', (tester) async {
    final client = await pump(tester, get: (_) => aiLearningAnswer(revision: 'rev-1'));
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningPath), isEmpty);
    expect(find.byKey(const ValueKey('aiLearningTickFirst')), findsOneWidget);

    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aiLearningTickFirst')), findsNothing);
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningPath).single.body, {
      'action': 'consent',
      'noticeVersion': 'approval2-test',
      'revision': 'rev-1',
      'locale': 'en',
      'checkboxChecked': true,
      'surface': 'settings_privacy_ai_learning',
    });
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('declining needs no tick, and never sends one', (tester) async {
    final client = await pump(tester, get: (_) => aiLearningAnswer());
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(decline);
    await tester.pumpAndSettle();
    final sent = client.calls('POST', aiLearningPath).single.body;
    expect([sent['action'], sent['checkboxChecked']], ['decline', false]);
  });

  // Mutant: post withdrawal to POST /approval2 or PUT /ai_improvement instead of POST /approval2/withdraw.
  for (final state in ['consented', 'pending_verification']) {
    testWidgets('$state can be withdrawn via one atomic route, also when it is no longer offered', (tester) async {
      final client = await pump(tester, get: (_) => aiLearningAnswer(offered: false, state: state));
      expect(find.byKey(const ValueKey('aiLearningState')), findsOneWidget);
      expect(consent, findsNothing);
      expect(decline, findsNothing);
      expect(box, findsNothing);
      expect(find.text(aiLearningSigned('expandedNotice')), findsOneWidget);
      await tester.scrollUntilVisible(turnOff, 300);
      await tester.tap(turnOff);
      await tester.pumpAndSettle();
      expect(client.calls('POST', aiLearningWithdrawPath).single.body, {'locale': 'en'});
      expect(client.calls('POST', aiLearningPath), isEmpty);
      expect(client.calls('PUT', _oldPath), isEmpty);
    });
  }

  // Mutants: show the new text or its box for the old yes; call the retired PUT route instead of POST /withdraw.
  for (final offered in [true, false]) {
    testWidgets('a yes to the old short box can only be turned off, using POST /withdraw (offered $offered)',
        (tester) async {
      final client = await pump(tester, get: (_) => aiLearningAnswer(offered: offered, earlier: 'signup-v1'));
      expect(find.text('On. You can change this at any time.'), findsOneWidget);
      for (final gone in [consent, decline, box, find.byKey(const ValueKey('aiLearningNoticeTitle'))]) {
        expect(gone, findsNothing);
      }
      await tester.scrollUntilVisible(turnOff, 300);
      await tester.tap(turnOff);
      await tester.pumpAndSettle();
      expect(client.calls('POST', aiLearningWithdrawPath).single.body, {'locale': 'en'});
      expect(client.calls('PUT', _oldPath), isEmpty);
      expect(client.calls('POST', aiLearningPath), isEmpty);
    });
  }

  testWidgets('turning off takes back both Approval 2 and an earlier yes in one POST /withdraw call', (tester) async {
    final client = await pump(tester, get: (_) => aiLearningAnswer(state: 'consented', earlier: 'signup-v1'));
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningWithdrawPath).single.body, {'locale': 'en'});
    expect(client.calls('PUT', _oldPath), isEmpty);
    expect(client.calls('POST', aiLearningPath), isEmpty);
  });

  // Mutants: keep stale UI after a failed withdraw; swallow error and navigate away; fail to clear state on reload.
  testWidgets('a failed withdrawal re-reads and allows retry; after success reload shows off', (tester) async {
    var active = true, online = false;
    final client = await pump(
      tester,
      start: '/settings/privacy',
      get: (_) => aiLearningAnswer(
        offered: false,
        state: active ? 'consented' : 'withdrawn',
        earlier: active ? 'signup-v1' : null,
      ),
      withdraw: (_) {
        if (!online) return const FakeHttpError(503, {'error': 'unavailable'});
        active = false;
        return {'state': 'withdrawn'};
      },
    );
    await tester.tap(row);
    await tester.pumpAndSettle();

    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aiLearningError')), findsOneWidget);
    expect(find.byType(AiLearningScreen), findsOneWidget);
    expect(client.calls('GET', aiLearningPath).length, greaterThanOrEqualTo(2));

    online = true;
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningWithdrawPath), hasLength(2));
    expect(client.calls('PUT', _oldPath), isEmpty);
    expect(find.byType(PrivacyScreen), findsOneWidget);
    expect(row, findsNothing);
  });

  // Mutant: block PrivacyScreen's AI learning row on /v1/family/privacy or /v1/family/me succeeding (breaks 426 apps).
  testWidgets('an older app getting 426 on sibling Privacy calls can still open and turn off AI learning',
      (tester) async {
    var active = true;
    final client = await pump(
      tester,
      start: '/settings/privacy',
      extraRoutes: {
        'GET /v1/family/privacy': (_) => const FakeHttpError(426, {'error': 'client_upgrade_required'}),
        'GET /v1/family/me': (_) => const FakeHttpError(426, {'error': 'client_upgrade_required'}),
      },
      get: (_) => aiLearningAnswer(offered: false, state: active ? 'consented' : 'withdrawn'),
      withdraw: (_) {
        active = false;
        return {'state': 'withdrawn'};
      },
    );
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(turnOff, findsOneWidget);
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningWithdrawPath), hasLength(1));
    expect(find.byType(PrivacyScreen), findsOneWidget);
    expect(row, findsNothing);
  });

  // Mutant: remove `ensureVisible`, and the line stays above the visible part.
  testWidgets('without the tick, the line about it comes into view, at 320 wide and 200 % text', (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer(), size: const Size(320, 640), textScale: 2);
    await tester.scrollUntilVisible(consent, 400, maxScrolls: 200);
    await tester.tap(consent);
    await tester.pumpAndSettle();
    final line = find.byKey(const ValueKey('aiLearningTickFirst'));
    final top = tester.getTopLeft(line).dy;
    expect(top, greaterThanOrEqualTo(0));
    expect(tester.getBottomLeft(line).dy, lessThan(640));
    expect(tester.getTopLeft(box).dy, inInclusiveRange(top, 640));
    expect(tester.getSemantics(line), matchesSemantics(label: 'To consent, tick the box first.', isLiveRegion: true));
  });

  testWidgets('not offered: no box, no buttons', (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer(offered: false, state: 'withdrawn'));
    expect(find.byKey(const ValueKey('aiLearningUnavailable')), findsOneWidget);
    expect(consent, findsNothing);
    expect(decline, findsNothing);
  });

  testWidgets('a text with a missing part is an error, never a shorter notice', (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer(copy: {'retentionAndModels': ''}));
    expect(find.byKey(const ValueKey('aiLearningLoadFailed')), findsOneWidget);
    expect(consent, findsNothing);
  });

  testWidgets('a failed save keeps the parent here; a new text or changed revision takes the tick away',
      (tester) async {
    var error = 'boom';
    var rev = 'rev-1';
    final client = await pump(
      tester,
      get: (_) => aiLearningAnswer(revision: rev),
      post: (_) {
        if (error == 'ok') return {'state': 'consented'};
        return FakeHttpError(error == 'approval2_changed' ? 409 : (error == 'boom' ? 500 : 400), {'error': error});
      },
    );
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aiLearningError')), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(box).value, isTrue);

    error = 'approval2_notice_outdated';
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('GET', aiLearningPath), hasLength(2));
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);

    // Mutant: ignore `409 approval2_changed`, keeping the stale revision and ticked box.
    error = 'approval2_changed';
    rev = 'rev-2';
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('GET', aiLearningPath), hasLength(3));
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);

    error = 'ok';
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('POST', aiLearningPath).last.body['revision'], 'rev-2');
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('the row in Privacy follows the server', (tester) async {
    for (final (answer, shown) in <(Object, bool)>[
      (aiLearningAnswer(), true),
      (aiLearningAnswer(offered: false), false),
      (aiLearningAnswer(offered: false, state: 'consented'), true),
      (aiLearningAnswer(offered: false, state: 'declined'), false),
      (aiLearningAnswer(offered: false, earlier: 'signup-v1'), true),
      (const FakeHttpError(404), false),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, get: (_) => answer, start: '/settings/privacy');
      expect(row, shown ? findsOneWidget : findsNothing, reason: '$shown');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the row opens the screen', (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer(), start: '/settings/privacy');
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(AiLearningScreen), findsOneWidget);
  });

  // Mutants: ignore `collecting` (say "On" or plain "Your choice is saved." while collecting is false);
  // default an absent `collecting` field to true.
  testWidgets('when collecting is false or omitted, a yes is saved as waiting and says so right after consent',
      (tester) async {
    for (final collecting in <bool?>[false, null]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, get: (_) => aiLearningAnswer(collecting: collecting));
      final l10n = AppLocalizations.of(tester.element(find.byType(AiLearningScreen)));
      await tester.tap(box);
      await tester.pumpAndSettle();
      await tester.tap(consent);
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiLearningSavedWaiting), findsOneWidget, reason: 'collecting=$collecting');
      expect(find.text(l10n.aiLearningSaved), findsNothing, reason: 'collecting=$collecting');

      await tester.pumpWidget(const SizedBox());
      await pump(
        tester,
        get: (_) => aiLearningAnswer(offered: false, collecting: collecting, state: 'consented'),
        start: '/settings/privacy',
      );
      expect(find.text(l10n.aiLearningWaiting), findsOneWidget, reason: 'privacy row collecting=$collecting');
      expect(find.text(l10n.aiLearningOn), findsNothing, reason: 'privacy row collecting=$collecting');
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiLearningWaiting), findsOneWidget, reason: 'screen state collecting=$collecting');
      expect(turnOff, findsOneWidget, reason: 'withdraw must stay reachable when collecting=$collecting');
    }
  });

  // Mutants: always show waiting text even when collecting is true; show waiting snackbar on decline.
  testWidgets('when collecting is true, consent shows normal saved and On state; decline shows normal saved',
      (tester) async {
    await pump(tester, get: (_) => aiLearningAnswer(collecting: true));
    final l10n = AppLocalizations.of(tester.element(find.byType(AiLearningScreen)));
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(find.text(l10n.aiLearningSaved), findsOneWidget);
    expect(find.text(l10n.aiLearningSavedWaiting), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, get: (_) => aiLearningAnswer(collecting: false));
    await tester.tap(decline);
    await tester.pumpAndSettle();
    expect(find.text(l10n.aiLearningSaved), findsOneWidget);
    expect(find.text(l10n.aiLearningSavedWaiting), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(
      tester,
      get: (_) => aiLearningAnswer(offered: false, collecting: true, state: 'consented'),
      start: '/settings/privacy',
    );
    expect(find.text(l10n.aiLearningOn), findsOneWidget);
    expect(find.text(l10n.aiLearningWaiting), findsNothing);
  });

  group('after the setup', () {
    final finish = find.byKey(const ValueKey('onboardingFinish'));

    testWidgets('asks once, on top of the dashboard, and never again after a parent leaves it', (tester) async {
      final client = await pump(tester, get: (_) => aiLearningAnswer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      expect(find.byType(AiLearningScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(client.calls('POST', aiLearningPath), isEmpty);

      await tester.pumpWidget(const SizedBox());
      await pump(tester, get: (_) => aiLearningAnswer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      expect(find.byType(AiLearningScreen), findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('the choice is stored as made after Approval 1', (tester) async {
      final client = await pump(tester, get: (_) => aiLearningAnswer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      await tester.tap(decline);
      await tester.pumpAndSettle();
      expect(client.calls('POST', aiLearningPath).single.body['surface'], 'post_approval1');
      expect(find.text('home'), findsOneWidget);
    });

    for (final (name, answer) in <(String, Object)>[
      ('not offered', aiLearningAnswer(offered: false)),
      ('already declined', aiLearningAnswer(state: 'declined')),
      ('withdrawn', aiLearningAnswer(state: 'withdrawn')),
      ('an old yes', aiLearningAnswer(earlier: 'signup-v1')),
      ('the server fails', const FakeHttpError(500)),
      ('no connection', const FakeNetworkError()),
    ]) {
      testWidgets('no question: $name', (tester) async {
        await pump(tester, get: (_) => answer, start: '/setup/done');
        await tester.tap(finish);
        await tester.pumpAndSettle();
        expect(find.byType(AiLearningScreen), findsNothing);
        expect(find.text('home'), findsOneWidget);
      });
    }
  });

  for (final code in ['en', 'ar', 'fr', 'tr', 'ur', 'id', 'ms']) {
    testWidgets('$code: 320 wide at 200 % text, nothing overflows and both buttons can be reached', (tester) async {
      final client = await pump(tester,
          get: (_) => aiLearningAnswer(), locale: Locale(code), size: const Size(320, 640), textScale: 2);
      expect(client.calls('GET', aiLearningPath).single.query['locale'], code);
      expect(find.byKey(const ValueKey('aiLearningEnglishOnly')), code == 'en' ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(decline, 400, maxScrolls: 200);
      expect(tester.takeException(), isNull);
      // The signed text is English until a translation is approved, so it stays left to right on an Arabic screen.
      expect(tester.widget<Text>(find.text(aiLearningSigned('declineButton'))).textDirection, TextDirection.ltr);
    });
  }

  group('before email confirmation', () {
    Map<String, dynamic> unverifiedFamily() {
      final base = familyMeTwoChildren();
      final parent = Map<String, dynamic>.from(base['parent'] as Map)
        ..['emailVerified'] = false
        ..['emailVerificationRequired'] = true
        ..['emailVerificationSent'] = true;
      return {...base, 'parent': parent, 'children': <dynamic>[]};
    }

    Future<FakeApiClient> openUnverifiedApp(
      WidgetTester tester, {
      required FakeRoute getApproval2,
      FakeRoute? withdraw,
    }) async {
      await const FlutterSecureStorage().write(key: 'jwt', value: 'saved-token');
      SharedPreferences.setMockInitialValues({
        kServerUrlKey: 'http://testserver',
        kLastSessionIdentityPreferenceKey: 'http://testserver|par-1|fam-1',
      });
      final api = FakeApiClient({
        ...standardRoutes(familyMe: unverifiedFamily()),
        'GET $aiLearningPath': getApproval2,
        'POST $aiLearningWithdrawPath': withdraw ?? (_) => {'state': 'withdrawn'},
      });
      await tester.pumpWidget(SessionScope(
        controller: SessionScopeController(tokenStore: api.sessionTokenStore),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          wsProvider.overrideWith((_) async => null),
        ],
        child: const FamilyShieldApp(),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      return api;
    }

    // Mutants: router forces /settings/privacy/ai-learning back to /verify-email; VerifyEmailScreen hides the
    // turn-off link when an active yes exists.
    testWidgets('an unconfirmed account with an active yes can reach AI learning and turn it off', (tester) async {
      var active = true;
      final api = await openUnverifiedApp(
        tester,
        getApproval2: (_) => aiLearningAnswer(offered: false, state: active ? 'consented' : 'withdrawn'),
        withdraw: (_) {
          active = false;
          return {'state': 'withdrawn'};
        },
      );
      expect(find.byType(VerifyEmailScreen), findsOneWidget);
      final verifyTurnOff = find.byKey(const ValueKey('verifyEmailAiLearningTurnOff'));
      expect(verifyTurnOff, findsOneWidget);

      await tester.tap(verifyTurnOff);
      await tester.pumpAndSettle();
      expect(find.byType(AiLearningScreen), findsOneWidget);
      expect(consent, findsNothing);
      expect(turnOff, findsOneWidget);

      await tester.scrollUntilVisible(turnOff, 300);
      await tester.tap(turnOff);
      await tester.pumpAndSettle();
      expect(api.calls('POST', aiLearningWithdrawPath), hasLength(1));
      expect(find.byType(VerifyEmailScreen), findsOneWidget);
      expect(verifyTurnOff, findsNothing);
    });

    // Mutant: let an unconfirmed account open aiLearningRoute and see the consent box/button.
    testWidgets('an unconfirmed account without an active yes sees no turn-off link and cannot say yes',
        (tester) async {
      await openUnverifiedApp(
        tester,
        getApproval2: (_) => aiLearningAnswer(offered: true, state: null),
      );
      expect(find.byType(VerifyEmailScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('verifyEmailAiLearningTurnOff')), findsNothing);

      final container = ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
      container.read(routerProvider).go(aiLearningRoute);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('aiLearningUnavailable')), findsOneWidget);
      expect(consent, findsNothing);
      expect(box, findsNothing);
    });

    // Mutant: evaluate pending_verification before earlierYes, hiding an active retired-box yes behind "Off until then."
    testWidgets('pending_verification alongside an earlier yes still reports On and allows turning off',
        (tester) async {
      await pump(
        tester,
        get: (_) => aiLearningAnswer(offered: false, state: 'pending_verification', earlier: 'signup-v1'),
        start: '/settings/privacy',
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(PrivacyScreen)));
      expect(find.text(l10n.aiLearningOn), findsOneWidget);
      expect(find.text(l10n.aiLearningPending), findsNothing);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiLearningOn), findsOneWidget);
      expect(turnOff, findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await openUnverifiedApp(
        tester,
        getApproval2: (_) => aiLearningAnswer(offered: false, state: 'pending_verification', earlier: 'signup-v1'),
      );
      final verifyTurnOff = find.byKey(const ValueKey('verifyEmailAiLearningTurnOff'));
      expect(verifyTurnOff, findsOneWidget);
      await tester.tap(verifyTurnOff);
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiLearningOn), findsOneWidget);
      expect(find.text(l10n.aiLearningPending), findsNothing);
      expect(turnOff, findsOneWidget);
    });
  });
}

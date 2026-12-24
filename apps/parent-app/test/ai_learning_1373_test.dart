import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/settings/ai_learning_screen.dart';
import 'package:familyshield_parent/features/settings/privacy_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';

/// #1373: the optional consent to AI model learning (Approval 2). The words are the server's; these rows use the signed
/// ones from its source, so the screen is tested with the real length.
const _path = '/v1/me/consents/approval2';
const _oldPath = '/v1/me/consents/ai_improvement';

String _signed(String key) {
  final source = File('../../services/api/src/lib/approval2Copy.ts').readAsStringSync();
  return RegExp('\\b$key:\\s*"([^"]+)"').firstMatch(source)!.group(1)!;
}

const _keys = [
  'screenTitle', 'expandedNotice', 'trainingContent', 'purposes', 'processingAndProviders', 'deIdentification',
  'retentionAndModels', 'otherPeopleAndLimitations', 'checkboxWording', 'consentButton', 'declineButton', 'withdrawalRoute',
];

Map<String, dynamic> _answer({bool offered = true, String? state, String? earlier, Map<String, dynamic> copy = const {}}) => {
      'offered': offered,
      'copy': {
        'noticeVersion': 'approval2-test',
        'locale': 'en',
        for (final key in _keys) key: _signed(key),
        ...copy,
      },
      'current': state == null ? null : {'effectiveState': state},
      'earlierYes': earlier == null ? null : {'textVersion': earlier},
      'trainingIntakeAvailable': false,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<FakeApiClient> pump(
    WidgetTester tester, {
    required FakeRoute get,
    FakeRoute? post,
    FakeRoute? put,
    String start = aiLearningRoute,
    Locale locale = const Locale('en'),
    Size size = const Size(400, 9000),
    double textScale = 1,
  }) async {
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/privacy': (_) => {'retention': {'alertDays': 365}},
      'GET $_path': get,
      'POST $_path': post ?? (_) => {'state': 'ok'},
      'PUT $_oldPath': put ?? (_) => {'granted': false},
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
    await pump(tester, get: (_) => _answer());
    for (final key in _keys) {
      expect(find.text(_signed(key)), findsOneWidget, reason: key);
    }
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);
    expect(tester.widget(consent).runtimeType, tester.widget(decline).runtimeType);
    expect(tester.getSize(consent).width, tester.getSize(decline).width);
    expect(tester.widget<OutlinedButton>(consent).style, tester.widget<OutlinedButton>(decline).style);
    expect(tester.widget<OutlinedButton>(consent).enabled, isTrue);
    expect(tester.widget<OutlinedButton>(decline).enabled, isTrue);
  });

  testWidgets('a yes needs the tick, and names the text it was given to', (tester) async {
    final client = await pump(tester, get: (_) => _answer());
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('POST', _path), isEmpty);
    expect(find.byKey(const ValueKey('aiLearningTickFirst')), findsOneWidget);

    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aiLearningTickFirst')), findsNothing);
    await tester.tap(consent);
    await tester.pumpAndSettle();
    expect(client.calls('POST', _path).single.body, {
      'action': 'consent',
      'noticeVersion': 'approval2-test',
      'locale': 'en',
      'checkboxChecked': true,
      'surface': 'settings_privacy_ai_learning',
    });
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('declining needs no tick, and never sends one', (tester) async {
    final client = await pump(tester, get: (_) => _answer());
    await tester.tap(box);
    await tester.pumpAndSettle();
    await tester.tap(decline);
    await tester.pumpAndSettle();
    final sent = client.calls('POST', _path).single.body;
    expect([sent['action'], sent['checkboxChecked']], ['decline', false]);
  });

  for (final state in ['consented', 'pending_verification']) {
    testWidgets('$state can be withdrawn, also when it is no longer offered', (tester) async {
      final client = await pump(tester, get: (_) => _answer(offered: false, state: state));
      expect(find.byKey(const ValueKey('aiLearningState')), findsOneWidget);
      expect(consent, findsNothing);
      expect(decline, findsNothing);
      expect(box, findsNothing);
      expect(find.text(_signed('expandedNotice')), findsOneWidget);
      await tester.tap(turnOff);
      await tester.pumpAndSettle();
      expect(client.calls('POST', _path).single.body['action'], 'withdraw');
      expect(client.calls('PUT', _oldPath), isEmpty);
    });
  }

  // Mutants: show the new text or its box for the old yes; send the old withdrawal to the new ledger.
  for (final offered in [true, false]) {
    testWidgets('a yes to the old short box can only be turned off (offered $offered)', (tester) async {
      final client = await pump(tester, get: (_) => _answer(offered: offered, earlier: 'signup-v1'));
      expect(find.text('On. You can change this at any time.'), findsOneWidget);
      for (final gone in [consent, decline, box, find.byKey(const ValueKey('aiLearningNoticeTitle'))]) {
        expect(gone, findsNothing);
      }
      await tester.tap(turnOff);
      await tester.pumpAndSettle();
      expect(client.calls('PUT', _oldPath).single.body, {'granted': false, 'textVersion': 'signup-v1', 'locale': 'en'});
      expect(client.calls('POST', _path), isEmpty);
    });
  }

  testWidgets('turning off takes back both when an old yes stands beside a new one', (tester) async {
    final client = await pump(tester, get: (_) => _answer(state: 'consented', earlier: 'signup-v1'));
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(client.calls('PUT', _oldPath), hasLength(1));
    expect(client.calls('POST', _path).single.body['action'], 'withdraw');
  });

  // Mutants: keep the old answer after the failure, and the old choice is taken back twice; say it is saved anyway.
  testWidgets('half a turning off: the screen shows what is left, and the next tap takes back only that', (tester) async {
    var oldYes = true, newYes = true, online = false;
    final client = await pump(
      tester,
      get: (_) => _answer(state: newYes ? 'consented' : 'withdrawn', earlier: oldYes ? 'signup-v1' : null),
      put: (_) {
        oldYes = false;
        return {'granted': false};
      },
      post: (_) {
        if (!online) return const FakeHttpError(503, {'error': 'unavailable'});
        newYes = false;
        return {'state': 'withdrawn'};
      },
    );
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aiLearningError')), findsOneWidget);
    expect(client.calls('GET', _path), hasLength(2));
    expect(find.text('On. You can change this at any time.'), findsOneWidget);
    expect(find.text('home'), findsNothing);

    online = true;
    await tester.tap(turnOff);
    await tester.pumpAndSettle();
    expect(client.calls('PUT', _oldPath), hasLength(1));
    expect(client.calls('POST', _path), hasLength(2));
    expect([oldYes, newYes], [false, false]);
    expect(find.text('home'), findsOneWidget);
  });

  // Mutant: remove `ensureVisible`, and the line stays above the visible part.
  testWidgets('without the tick, the line about it comes into view, at 320 wide and 200 % text', (tester) async {
    await pump(tester, get: (_) => _answer(), size: const Size(320, 640), textScale: 2);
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
    await pump(tester, get: (_) => _answer(offered: false, state: 'withdrawn'));
    expect(find.byKey(const ValueKey('aiLearningUnavailable')), findsOneWidget);
    expect(consent, findsNothing);
    expect(decline, findsNothing);
  });

  testWidgets('a text with a missing part is an error, never a shorter notice', (tester) async {
    await pump(tester, get: (_) => _answer(copy: {'retentionAndModels': ''}));
    expect(find.byKey(const ValueKey('aiLearningLoadFailed')), findsOneWidget);
    expect(consent, findsNothing);
  });

  testWidgets('a failed save keeps the parent here; a new text takes the tick away', (tester) async {
    var error = 'boom';
    final client = await pump(
      tester,
      get: (_) => _answer(),
      post: (_) => FakeHttpError(error == 'boom' ? 500 : 400, {'error': error}),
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
    expect(client.calls('GET', _path), hasLength(2));
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);
  });

  testWidgets('the row in Privacy follows the server', (tester) async {
    for (final (answer, shown) in <(Object, bool)>[
      (_answer(), true),
      (_answer(offered: false), false),
      (_answer(offered: false, state: 'consented'), true),
      (_answer(offered: false, state: 'declined'), false),
      (_answer(offered: false, earlier: 'signup-v1'), true),
      (const FakeHttpError(404), false),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, get: (_) => answer, start: '/settings/privacy');
      expect(row, shown ? findsOneWidget : findsNothing, reason: '$shown');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the row opens the screen', (tester) async {
    await pump(tester, get: (_) => _answer(), start: '/settings/privacy');
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(AiLearningScreen), findsOneWidget);
  });

  group('after the setup', () {
    final finish = find.byKey(const ValueKey('onboardingFinish'));

    testWidgets('asks once, on top of the dashboard, and never again after a parent leaves it', (tester) async {
      final client = await pump(tester, get: (_) => _answer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      expect(find.byType(AiLearningScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(client.calls('POST', _path), isEmpty);

      await tester.pumpWidget(const SizedBox());
      await pump(tester, get: (_) => _answer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      expect(find.byType(AiLearningScreen), findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('the choice is stored as made after Approval 1', (tester) async {
      final client = await pump(tester, get: (_) => _answer(), start: '/setup/done');
      await tester.tap(finish);
      await tester.pumpAndSettle();
      await tester.tap(decline);
      await tester.pumpAndSettle();
      expect(client.calls('POST', _path).single.body['surface'], 'post_approval1');
      expect(find.text('home'), findsOneWidget);
    });

    for (final (name, answer) in <(String, Object)>[
      ('not offered', _answer(offered: false)),
      ('already declined', _answer(state: 'declined')),
      ('withdrawn', _answer(state: 'withdrawn')),
      ('an old yes', _answer(earlier: 'signup-v1')),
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
          get: (_) => _answer(), locale: Locale(code), size: const Size(320, 640), textScale: 2);
      expect(client.calls('GET', _path).single.query['locale'], code);
      expect(find.byKey(const ValueKey('aiLearningEnglishOnly')), code == 'en' ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(decline, 400, maxScrolls: 200);
      expect(tester.takeException(), isNull);
      // The signed text is English until a translation is approved, so it stays left to right on an Arabic screen.
      expect(tester.widget<Text>(find.text(_signed('declineButton'))).textDirection, TextDirection.ltr);
    });
  }
}

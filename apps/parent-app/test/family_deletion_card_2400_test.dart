import 'package:familyshield_parent/features/dashboard/family_deletion_card.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

const _get = 'GET /v1/family/deletion';
const _post = 'POST /v1/family/deletion/cancel';

Map<String, dynamic> _waiting({bool byMe = true, String id = 'fd-1'}) => {
      'deletion': {'id': id, 'deleteAt': DateTime(2027, 1, 4, 15, 30).toUtc().toIso8601String(), 'byMe': byMe},
    };

/// #2400: every parent sees the waiting deletion and cancels it with one tap.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<FakeApiClient> pump(WidgetTester tester, Map<String, FakeRoute> routes, {String language = 'en'}) async {
    final api = FakeApiClient(routes);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => Scaffold(body: ListView(children: const [FamilyDeletionCard()]))),
      GoRoute(path: '/settings/password', builder: (_, __) => const Scaffold(body: Text('password page'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp.router(
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  AppLocalizations words(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(FamilyDeletionCard)));
  final card = find.byKey(const ValueKey('familyDeletionCard'));
  final cancel = find.byKey(const ValueKey('familyDeletionCancel'));
  final password = find.byKey(const ValueKey('familyDeletionChangePassword'));
  final plain = RegExp('[\u2066\u2068\u2069\u200B]');
  String shown(WidgetTester tester) =>
      tester.widgetList<Text>(find.descendant(of: card, matching: find.byType(Text))).map((t) => t.data ?? '').join('\n').replaceAll(plain, '');

  testWidgets('nothing waits: no card', (tester) async {
    await pump(tester, {_get: (_) => {'deletion': null}});
    expect(card, findsNothing);
  });

  testWidgets('a server that does not know the route: no card', (tester) async {
    await pump(tester, {});
    expect(card, findsNothing);
  });

  testWidgets('the owner sees the day and cancels, then can change the password', (tester) async {
    var waiting = true;
    final api = await pump(tester, {
      _get: (_) => waiting ? _waiting() : {'deletion': null},
      _post: (_) {
        waiting = false;
        return {'ok': true};
      },
    });
    final l10n = words(tester);
    expect(shown(tester), contains('Your family will be deleted on Jan 4, 2027 at 3:30\u00A0PM'));
    expect(shown(tester), contains(l10n.familyDeletionMine));
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(api.requests.where((r) => r.method == 'POST').single.data, {'id': 'fd-1'});
    expect(shown(tester), contains(l10n.familyDeletionCancelled));
    expect(shown(tester), contains(l10n.familyDeletionCancelledMine));
    expect(cancel, findsNothing);
    await tester.tap(password);
    await tester.pumpAndSettle();
    expect(find.text('password page'), findsOneWidget);
  });

  testWidgets('a guardian sees who asked, cancels, and reads nothing about a password', (tester) async {
    await pump(tester, {_get: (_) => _waiting(byMe: false), _post: (_) => {'ok': true}});
    final l10n = words(tester);
    expect(shown(tester), contains(l10n.familyDeletionByOwner));
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(shown(tester), '${l10n.familyDeletionCancelled}\n${l10n.familyDeletionNothingDeleted}');
    expect(password, findsNothing);
  });

  testWidgets('after another parent cancelled one: no button, and where to write', (tester) async {
    final answer = _waiting(byMe: false);
    (answer['deletion'] as Map<String, dynamic>)['canCancel'] = false;
    await pump(tester, {_get: (_) => answer});
    expect(shown(tester), contains('This time only the owner can cancel.'));
    expect(shown(tester), contains('support@osratech.com'));
    expect(cancel, findsNothing);
  });

  testWidgets('the server says only the owner can cancel: the card is read again', (tester) async {
    var canCancel = true;
    await pump(tester, {
      _get: (_) {
        final answer = _waiting(byMe: false);
        (answer['deletion'] as Map<String, dynamic>)['canCancel'] = canCancel;
        return answer;
      },
      _post: (_) {
        canCancel = false;
        return const FakeHttpError(403, {'error': 'owner_only'});
      },
    });
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    expect(shown(tester), contains('This time only the owner can cancel.'));
  });

  testWidgets('too late: it says so and never that nothing was deleted', (tester) async {
    await pump(tester, {_get: (_) => _waiting(), _post: (_) => const FakeHttpError(409, {'error': 'deletion_not_waiting'})});
    final l10n = words(tester);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(shown(tester), '${l10n.familyDeletionTooLate}\n${l10n.familyDeletionTooLateBody}');
    expect(cancel, findsNothing);
  });

  testWidgets('no connection: the card stays and the button works again', (tester) async {
    await pump(tester, {_get: (_) => _waiting(), _post: (_) => const FakeNetworkError()});
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(shown(tester), contains(words(tester).errorNoConnection));
    expect(shown(tester), contains(words(tester).familyDeletionMine));
    expect(tester.widget<FilledButton>(cancel).onPressed, isNotNull);
  });

  testWidgets('a new request after a cancelled one is shown when the app comes back', (tester) async {
    var id = 'fd-1';
    await pump(tester, {_get: (_) => _waiting(id: id), _post: (_) => {'ok': true}});
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(password, findsOneWidget);
    id = 'fd-2';
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(cancel, findsOneWidget);
    expect(password, findsNothing);
  });

  for (final (reason, byMe) in [('ended_changed', true), ('ended_used', true), ('ended_family', true), ('ended', true), (null, false)]) {
    testWidgets('OSRA ended it ($reason, owner: $byMe): it says so until the parent takes it away', (tester) async {
      final routes = <String, FakeRoute>{
        _get: (_) => {
              'deletion': null,
              'ended': {'id': 'fd-1', 'byMe': byMe, if (reason != null) 'reason': reason},
            },
      };
      await pump(tester, routes);
      final l10n = words(tester);
      final body = switch (reason) {
        'ended_changed' => l10n.familyDeletionEndedChanged,
        'ended_used' => l10n.familyDeletionEndedUsed,
        'ended_family' => l10n.familyDeletionEndedFamily,
        'ended' => l10n.familyDeletionEndedBody,
        _ => l10n.familyDeletionNothingDeleted,
      };
      expect(shown(tester), '${l10n.familyDeletionEnded}\n$body\n${l10n.dismiss}');
      expect(cancel, findsNothing);
      await tester.tap(find.byKey(const ValueKey('familyDeletionDismiss')));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, routes);
      expect(card, findsNothing);
    });
  }

  // The hour follows the phone's 12 or 24-hour clock (#1613). Mutant: always write 24 hours.
  for (final (language, use24, at) in [
    ('en', false, 'at 3:30\u00A0PM'),
    ('en', true, 'at 15:30'),
    ('ar', false, 'في 3:30\u00A0م'),
    ('ar', true, 'في 15:30'),
    ('id', true, 'pukul 15.30'),
    ('ms', false, 'jam 3:30\u00A0PTG'),
    ('ms', true, 'jam 15:30'),
  ]) {
    testWidgets('$language has its own word for "at" between the day and the hour, 24-hour phone: $use24', (tester) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = use24;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await pump(tester, {_get: (_) => _waiting()}, language: language);
      expect(shown(tester), contains(' $at'));
    });
  }
}

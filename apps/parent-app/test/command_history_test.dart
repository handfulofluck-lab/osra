import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/command_history_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpScreen(WidgetTester tester, Widget home, FakeApiClient api,
      {Size? surface, Locale locale = const Locale('en')}) async {
    if (surface != null) {
      tester.view.physicalSize = surface;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(home, locale: locale),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Route table with canned device histories, keyed by device id.
  FakeApiClient historyApi({
    Map<String, List<Map<String, dynamic>>> histories =
        const <String, List<Map<String, dynamic>>>{
      'dev-1': [],
      'dev-2': [],
    },
  }) =>
      FakeApiClient({
        ...standardRoutes(),
        for (final entry in histories.entries)
          'GET /v1/devices/${entry.key}/commands/history': (_) =>
              {'items': entry.value},
      });

  final now = DateTime.now();
  List<Map<String, dynamic>> allStates() => [
        commandJson('cmd-acked', 'lock', 'acked',
            now.subtract(const Duration(minutes: 5)),
            deliveredAt: now.subtract(const Duration(minutes: 4)),
            ackedAt: now.subtract(const Duration(minutes: 3))),
        commandJson('cmd-delivered', 'ring', 'delivered',
            now.subtract(const Duration(minutes: 2)),
            deliveredAt: now.subtract(const Duration(minutes: 1))),
        commandJson('cmd-pending', 'pause_internet', 'pending',
            now.subtract(const Duration(minutes: 1))),
        commandJson('cmd-failed', 'unlock', 'failed',
            now.subtract(const Duration(minutes: 6)),
            deliveredAt: now.subtract(const Duration(minutes: 6)),
            ackedAt: now.subtract(const Duration(minutes: 5))),
        commandJson('cmd-expired', 'locate_now', 'expired',
            now.subtract(const Duration(hours: 1))),
      ];

  group('CommandHistoryScreen', () {
    final refusalCopies = {
      'en': "iPad Air didn't ring: ringing is off on that device.",
      'ar': 'لم يرنّ iPad Air: الرنين غير مفعّل على ذلك الجهاز.',
    };
    for (final entry in refusalCopies.entries) {
      // Mutant: fall through to commandFailed for alarm_permission_denied.
      testWidgets('a failed Ring explains how to enable it (${entry.key})',
          (tester) async {
        var failed = false;
        final api = FakeApiClient({
          ...standardRoutes(
            familyMe: familyMeTwoChildren(
              alexPlatform: 'ios',
              alexModel: 'iPad Air',
            ),
          ),
          'GET /v1/devices/dev-1/commands/history': (_) => {
                'items': [
                  commandJson(
                    'ring-command',
                    'ring',
                    failed ? 'failed' : 'pending',
                    now,
                    ackedAt: failed ? now : null,
                    result: failed ? {'reason': 'alarm_permission_denied'} : null,
                  ),
                ],
              },
        });
        await pumpScreen(
          tester,
          const CommandHistoryScreen(childId: 'child-1'),
          api,
          locale: Locale(entry.key),
        );
        final screen = tester.element(find.byType(CommandHistoryScreen));
        final l10n = AppLocalizations.of(screen);
        expect(find.text(l10n.commandStatus('pending')), findsOneWidget);
        expect(find.textContaining(entry.value), findsNothing);

        failed = true;
        final effects = Provider<RealtimeEffects>(RealtimeEffects.fromRef);
        applyRealtimeMessage(ProviderScope.containerOf(screen).read(effects), {
          'type': 'command_acked',
          'payload': {
            'deviceId': 'dev-1',
            'commandId': 'ring-command',
            'status': 'failed',
          },
        });
        await flushFakeHttp(tester);
        await tester.pumpAndSettle();

        expect(api.calls('GET', '/v1/devices/dev-1/commands/history'), hasLength(2));
        expect(find.text(l10n.commandStatus('pending')), findsNothing);
        expect(find.text(l10n.commandStatus('failed')), findsOneWidget);
        expect(find.textContaining(entry.value), findsOneWidget);
        expect(find.text(l10n.commandFailed), findsNothing);
      });
    }

    testWidgets('lists every command with its real queue state and timestamps',
        (tester) async {
      final api = historyApi(histories: {'dev-1': allStates(), 'dev-2': []});
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      expect(find.text('Pixel 7a'), findsOneWidget);
      expect(find.text('Lock'), findsOneWidget);
      expect(find.text('Ring'), findsOneWidget);
      expect(find.text('Pause internet'), findsOneWidget);
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.text('Locate now'), findsOneWidget);

      expect(find.text('Confirmed by device'), findsOneWidget);
      expect(find.text('Delivered — awaiting device confirmation'),
          findsOneWidget);
      expect(find.text('Pending — waiting for the device'), findsOneWidget);
      expect(find.text("Couldn't run on device"), findsOneWidget);
      expect(find.text('Expired before delivery'), findsOneWidget);
      expect(find.textContaining('Created '), findsNWidgets(5));
    });

    testWidgets(
        "shows the agent's refusal reason on a command the device settled failed",
        (tester) async {
      // Issue #231: the refusal arrives as an ack long after the POST, so the history card is the
      // only place the parent can learn why it did not take effect.
      final api = historyApi(histories: {
        'dev-1': [
          commandJson('cmd-failed', 'lock', 'failed',
              now.subtract(const Duration(minutes: 6)),
              deliveredAt: now.subtract(const Duration(minutes: 6)),
              ackedAt: now.subtract(const Duration(minutes: 5)),
              result: const {'reason': 'lock_screen_unavailable'}),
        ],
        'dev-2': [],
      });
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      expect(
        find.textContaining("The lock can't hold on your child's device"),
        findsOneWidget,
      );
      expect(find.text("Couldn't run on device"), findsWidgets);
    });

    testWidgets('#1808 history uses the affected device platform for each lock refusal',
        (tester) async {
      // Mutant: reuse Android copy for both sections or infer the platform from the child.
      Map<String, dynamic> failedLock(String deviceId) => commandJson(
            'lock-$deviceId',
            'lock',
            'failed',
            now,
            deviceId: deviceId,
            result: const {'reason': 'lock_screen_unavailable'},
          );
      final api = FakeApiClient({
        ...standardRoutes(familyMe: familyMeMixedDevices()),
        'GET /v1/devices/dev-1/commands/history': (_) => {
              'items': [failedLock('dev-1'), failedLock('')],
            },
        'GET /v1/devices/dev-3/commands/history': (_) => {
              'items': [failedLock('dev-3')],
            },
      });
      await pumpScreen(tester, const CommandHistoryScreen(childId: 'child-1'), api);

      final iphone = find.ancestor(of: find.text('iPhone 13'), matching: find.byType(Card));
      final android = find.ancestor(of: find.text('Galaxy Tab'), matching: find.byType(Card));
      expect(find.descendant(of: iphone, matching: find.textContaining('allow access to Screen Time')), findsOneWidget);
      expect(find.descendant(of: iphone, matching: find.textContaining('finish the permission steps')), findsOneWidget);
      expect(find.descendant(of: iphone, matching: find.textContaining('accessibility service')), findsNothing);
      expect(find.descendant(of: android, matching: find.textContaining('accessibility service')), findsOneWidget);
      expect(find.descendant(of: android, matching: find.textContaining('Screen Time')), findsNothing);
    });

    // Mutant: read the reason of a row that didn't fail -> "Couldn't send the command" under a confirmed Unlock.
    for (final screen in const [
      ChildDetailScreen(childId: 'child-1'),
      CommandHistoryScreen(childId: 'child-1'),
    ]) {
      testWidgets('#2249 an Unlock made with the parent PIN shows no failure (${screen.runtimeType})',
          (tester) async {
        final api = historyApi(histories: {
          'dev-1': [
            commandJson('pin-unlock', 'unlock', 'acked', now,
                deliveredAt: now, ackedAt: now, result: const {'reason': 'parent_pin'}),
            commandJson('replaced', 'lock', 'expired',
                now.subtract(const Duration(minutes: 1)),
                result: const {'reason': 'superseded'}),
          ],
          'dev-2': [],
        });
        await pumpScreen(tester, screen, api);

        final l10n = AppLocalizations.of(tester.element(find.byWidget(screen)));
        expect(find.textContaining(l10n.commandStatus('acked')), findsOneWidget);
        expect(find.text(l10n.commandFailed), findsNothing);
      });
    }

    testWidgets('a failed command with no reported reason shows no invented one',
        (tester) async {
      final api = historyApi(histories: {
        'dev-1': [
          commandJson('cmd-failed', 'unlock', 'failed',
              now.subtract(const Duration(minutes: 6)),
              deliveredAt: now.subtract(const Duration(minutes: 6)),
              ackedAt: now.subtract(const Duration(minutes: 5))),
        ],
        'dev-2': [],
      });
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      expect(find.text("Couldn't run on device"), findsWidgets);
      expect(find.textContaining('could not'), findsNothing);
    });

    // Plan 3.6 acceptance: UI never says "sent" for an unacked command.
    testWidgets(
        'never says "sent" for a pending or delivered-but-unacked command',
        (tester) async {
      final api = historyApi(histories: {
        'dev-1': [
          commandJson('cmd-delivered', 'ring', 'delivered',
              now.subtract(const Duration(minutes: 2)),
              deliveredAt: now.subtract(const Duration(minutes: 1))),
          commandJson('cmd-pending', 'pause_internet', 'pending',
              now.subtract(const Duration(minutes: 1))),
        ],
        'dev-2': [],
      });
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      expect(find.text('Delivered — awaiting device confirmation'),
          findsOneWidget);
      expect(find.text('Pending — waiting for the device'), findsOneWidget);
      expect(find.text('Confirmed by device'), findsNothing);
      expect(find.textContaining(RegExp(r'\bsent\b', caseSensitive: false)),
          findsNothing);
    });

    testWidgets('an unacked command on the device card is not called sent',
        (tester) async {
      final api = historyApi(histories: {
        'dev-1': [
          commandJson('cmd-delivered', 'ring', 'delivered',
              now.subtract(const Duration(minutes: 2)),
              deliveredAt: now.subtract(const Duration(minutes: 1))),
        ],
        'dev-2': [],
      });
      await pumpScreen(
          tester, const ChildDetailScreen(childId: 'child-1'), api);

      expect(
          find.textContaining(
              'Latest: Ring · Delivered — awaiting device confirmation'),
          findsOneWidget);
      expect(find.textContaining(RegExp(r'\bsent\b', caseSensitive: false)),
          findsNothing);
    });

    testWidgets('#1808 iPhone card gives Screen Time help after a failed lock',
        (tester) async {
      // Mutant: omit the platform when rendering the card's latest command.
      final api = FakeApiClient({
        ...standardRoutes(
          familyMe: familyMeTwoChildren(alexPlatform: 'ios', alexModel: 'iPhone 13'),
        ),
        'GET /v1/devices/dev-1/commands/history': (_) => {
              'items': [
                commandJson('refused-lock', 'lock', 'failed', now,
                    result: const {'reason': 'lock_screen_unavailable'}),
              ],
            },
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);
      expect(find.textContaining('allow access to Screen Time'), findsOneWidget);
      expect(find.textContaining('accessibility service'), findsNothing);
    });

    for (final isHttpError in [false, true]) {
      testWidgets('#1808 iPhone toast gives Screen Time help (HTTP error: $isHttpError)',
          (tester) async {
        // Mutant: drop the platform when routing either immediate refusal to the mapper.
        final api = FakeApiClient({
          ...standardRoutes(
            familyMe: familyMeTwoChildren(alexPlatform: 'ios', alexModel: 'iPhone 13'),
          ),
          'POST /v1/devices/dev-1/command': (_) => isHttpError
              ? const FakeHttpError(409, {'error': 'lock_screen_unavailable'})
              : {'status': 'failed', 'reason': 'lock_screen_unavailable'},
        });
        await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);
        final lock = find.byKey(const ValueKey('deviceAction-lock-dev-1'));
        await tester.ensureVisible(lock);
        await tester.pumpAndSettle();
        await tester.tap(lock);
        await flushFakeHttp(tester);
        await tester.pump(const Duration(milliseconds: 400));

        final snackBar = find.byType(SnackBar);
        expect(find.descendant(of: snackBar, matching: find.textContaining('allow access to Screen Time')), findsOneWidget);
        expect(find.descendant(of: snackBar, matching: find.textContaining('accessibility service')), findsNothing);
      });
    }

    testWidgets('a refused command on the device card names the fix, not permission_required (#435)', (tester) async {
      // The third call site of commandErrorText: child detail's own `on DioException` branch. The map
      // and the geofence dialog have rows; without this one the shared unit row would be the only
      // evidence for a branch that decides what a parent sees when the API refuses.
      final api = FakeApiClient({
        ...standardRoutes(),
        // both devices, because which card renders first depends on the family fixture
        for (final id in ['dev-1', 'dev-2'])
          'POST /v1/devices/$id/command': (_) =>
              const FakeHttpError(403, {'error': 'permission_required', 'permission': 'devices'}),
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      final ring = find.widgetWithIcon(FilledButton, Icons.notifications_active).first;
      await tester.ensureVisible(ring);
      await tester.pumpAndSettle();
      await tester.tap(ring);
      await tester.pumpAndSettle();

      expect(find.textContaining("You don't have permission to send Ring to"), findsOneWidget,
          reason: 'the refusal names the command and the device, in a sentence');
      expect(find.textContaining('can give you access'), findsOneWidget);
      expect(find.textContaining('permission_required'), findsNothing,
          reason: 'a mapped refusal is not shown as a wire code');
    });

    testWidgets('a refused bonus says why, and the POST fired (#441)', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/controls/children/child-1/bonus': (_) =>
            const FakeHttpError(428, {'error': 'parental_consent_required', 'childId': 'child-1'}),
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      // the real label is "+15", not "+15 min" — read, not guessed — and it sits below the fold
      await tester.ensureVisible(find.text('\u2066+15\u2069'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('\u2066+15\u2069'));
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), hasLength(1));
      expect(
          find.text(
              "This change was not saved: this child has no active consent, so monitoring is paused. Open Parental consent on the child's page to see why."),
          findsOneWidget);
      expect(find.textContaining('parental_consent_required'), findsNothing);
    });

    testWidgets('a refused wind-down says why, and the POST fired (#441)', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/controls/children/child-1/wind-down': (_) =>
            const FakeHttpError(428, {'error': 'parental_consent_required', 'childId': 'child-1'}),
      });
      // a taller surface, because the card sits in a lazy list that is not built at 800x600
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api,
          surface: const Size(420, 2600));

      final windDown = find.widgetWithIcon(OutlinedButton, Icons.bedtime_outlined);
      expect(windDown, findsOneWidget, reason: 'the taller surface must build the card');
      await tester.tap(windDown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('15 min'));
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/controls/children/child-1/wind-down'), hasLength(1));
      expect(
          find.text(
              "This change was not saved: this child has no active consent, so monitoring is paused. Open Parental consent on the child's page to see why."),
          findsOneWidget);
      expect(find.textContaining('parental_consent_required'), findsNothing);
    });

    testWidgets('empty history shows an honest empty state per device',
        (tester) async {
      final api = historyApi();
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      expect(find.text('No commands yet'), findsWidgets);
      expect(find.textContaining('Confirmed by device'), findsNothing);
    });

    testWidgets(
        'a failed history request explains the failure and Retry refetches',
        (tester) async {
      var calls = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) {
          calls++;
          return calls == 1
              ? const FakeHttpError(500, {'error': 'history_unavailable'})
              : {
                  'items': [
                    commandJson('cmd-acked', 'lock', 'acked',
                        now.subtract(const Duration(minutes: 1)),
                        deliveredAt: now.subtract(const Duration(minutes: 1)),
                        ackedAt: now),
                  ],
                };
        },
        'GET /v1/devices/dev-2/commands/history': (_) => {'items': <dynamic>[]},
      });
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api);

      // #841 condition 1: the message is now a whole sentence (Arabic Bureau's line, English mirroring it),
      // so the row matches the sentence the app actually ships rather than the fragment it used to show.
      expect(find.text('Could not load command history. Check your connection and try again.'), findsOneWidget);
      expect(calls, 1);

      await tester.tap(find.text('Retry'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(calls, 2);
      expect(find.text('Could not load command history. Check your connection and try again.'), findsNothing);
      expect(find.text('Confirmed by device'), findsOneWidget);
    });

  /// Ahmed's N1 on #841 (6967168641): the inner history card printed the raw exception under the sentence,
  /// which the outer error state no longer does. Mutant: put the `Text('$e')` back and this row goes red —
  /// it is a different code path from the summary row #841 fixed, which is how it survived that review.
  testWidgets('a failed device history prints the sentence and Retry, never the exception', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/commands/history': (_) => const FakeHttpError(500),
    });
    await pumpScreen(tester, const CommandHistoryScreen(childId: 'child-1'), api);

    expect(find.text('Could not load command history. Check your connection and try again.'), findsWidgets);
    expect(find.text('Retry'), findsWidgets);
    for (final raw in ['DioException', 'Exception', 'bad response', ': null', 'null']) {
      expect(find.textContaining(raw), findsNothing, reason: 'raw "$raw" reached the screen');
    }
  });


    testWidgets('layout survives a long device model at 320x568',
        (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(
          familyMe: familyMeTwoChildren(
              alexModel: 'Samsung Galaxy S24 Ultra Enterprise Edition 5G'),
        ),
        'GET /v1/devices/dev-1/commands/history': (_) => {'items': allStates()},
        'GET /v1/devices/dev-2/commands/history': (_) => {'items': <dynamic>[]},
      });
      await pumpScreen(
          tester, const CommandHistoryScreen(childId: 'child-1'), api,
          surface: const Size(320, 568));

      final exceptions = <Object>[];
      while (true) {
        final e = tester.takeException();
        if (e == null) break;
        exceptions.add(e);
      }
      expect(exceptions, isEmpty, reason: exceptions.join('\n'));
    });
  });

  group('Reachability from the child detail screen', () {
    testWidgets(
        'the device card Delivery status button opens the history screen',
        (tester) async {
      final api = historyApi(histories: {'dev-1': allStates(), 'dev-2': []});
      final router = GoRouter(
        initialLocation: '/child/child-1',
        routes: [
          GoRoute(
              path: '/child/:id',
              builder: (_, s) =>
                  ChildDetailScreen(childId: s.pathParameters['id']!)),
          GoRoute(
              path: '/child/:id/commands',
              builder: (_, s) =>
                  CommandHistoryScreen(childId: s.pathParameters['id']!)),
        ],
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await tester.pumpAndSettle();

      final overviewScrollable = find
          .byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical)
          .first;
      await tester.scrollUntilVisible(find.text('Delivery status'), 120,
          scrollable: overviewScrollable);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delivery status'));
      await tester.pumpAndSettle();

      expect(find.byType(CommandHistoryScreen), findsOneWidget);
      expect(find.text('Command delivery'), findsOneWidget);
    });

    testWidgets(
        'commandStatusColor meets WCAG AA (>= 4.5:1) across all states in light and dark themes (#968)',
        (tester) async {
      double contrastRatio(Color fg, Color bg) {
        final l1 = fg.computeLuminance();
        final l2 = bg.computeLuminance();
        final hi = l1 > l2 ? l1 : l2;
        final lo = l1 > l2 ? l2 : l1;
        return (hi + 0.05) / (lo + 0.05);
      }

      // Mutant: reverting pending to Colors.amber.shade800 (~1.97:1) or acked to
      // Colors.green.shade700 (~3.5:1) breaks this WCAG AA assertion.
      for (final entry in [('light', AppTheme.light), ('dark', AppTheme.dark)]) {
        final label = entry.$1;
        final theme = entry.$2;
        late BuildContext captured;
        await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: Builder(builder: (ctx) {
            captured = ctx;
            return const SizedBox.shrink();
          }),
        ));
        final tokens = captured.tokens;
        final surfaces = [
          ('surface', tokens.surface),
          ('surfaceContainer', tokens.surfaceContainer),
          ('surfaceVariant', tokens.surfaceVariant),
        ];
        for (final status in const ['acked', 'delivered', 'failed', 'expired', 'pending']) {
          final fg = commandStatusColor(captured, status);
          for (final s in surfaces) {
            final ratio = contrastRatio(fg, s.$2);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason: '$label/$status against ${s.$1} must meet WCAG AA (>= 4.5:1), got ${ratio.toStringAsFixed(2)}:1',
            );
          }
        }
      }
    });

    testWidgets(
        'renders themed status text and icons cleanly at 100% and 200% text scale in light and dark (#968)',
        (tester) async {
      for (final dark in const [false, true]) {
        for (final scale in const [1.0, 2.0]) {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });

          final api = historyApi(histories: {
            'dev-1': [
              commandJson('cmd-pending', 'pause_internet', 'pending', now),
              commandJson('cmd-acked', 'lock', 'acked', now, ackedAt: now),
            ],
            'dev-2': [],
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light,
              darkTheme: AppTheme.dark,
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const CommandHistoryScreen(childId: 'child-1'),
            ),
          ));
          await tester.pumpAndSettle();

          final expectedTokens = dark ? AppTokens.dark : AppTokens.light;
          final pendingText = tester.widget<Text>(find.text('Pending — waiting for the device'));
          final ackedText = tester.widget<Text>(find.text('Confirmed by device'));
          expect(pendingText.style?.color, expectedTokens.warn);
          expect(ackedText.style?.color, expectedTokens.ok);
          expect(find.byIcon(Icons.schedule), findsOneWidget);
          expect(find.byIcon(Icons.check_circle), findsOneWidget);
        }
      }
    });
  });
}

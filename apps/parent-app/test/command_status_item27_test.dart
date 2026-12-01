import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/command_history_screen.dart';
import 'package:familyshield_parent/features/children/pending_command_watcher.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';

import 'fake_api_client.dart';
import 'realtime_refresh_test.dart';
import 'test_app.dart';

/// #1305 Item 27: Command status stuck on "Pending — waiting for the device"
/// and rules-pending banner not clearing after bonus time / command execution.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('Item 27 realtime + websocket reconnect', () {
    test('command_delivered invalidates command history only', () {
      final effects = RecordingEffects();
      applyRealtimeMessage(effects, {
        'type': 'command_delivered',
        'payload': {
          'deviceId': 'dev-1',
          'count': 1,
          'commandIds': ['cmd-1'],
          'childId': 'child-1',
        },
      });

      // Mutant: remove `case 'command_delivered':` from applyRealtimeMessage and this fails.
      expect(effects.commandHistory, 1);
      expect(effects.family, 0);
      expect(effects.alerts, 0);
      expect(effects.unacknowledged, 0);
    });

    test('command_delivered refetches deviceCommandHistoryProvider pending -> delivered', () async {
      var status = 'pending';
      DateTime? deliveredAt;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) => {
              'items': [
                commandJson(
                  'cmd-27',
                  'lock',
                  status,
                  DateTime.now(),
                  deliveredAt: deliveredAt,
                ),
              ],
            },
      });
      final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      final before =
          await container.read(deviceCommandHistoryProvider('dev-1').future);
      expect(before.single.status, 'pending');

      status = 'delivered';
      deliveredAt = DateTime.now();
      applyRealtimeMessage(
        container.read(Provider<RealtimeEffects>((r) => RealtimeEffects.fromRef(r))),
        {
          'type': 'command_delivered',
          'payload': {
            'deviceId': 'dev-1',
            'count': 1,
            'commandIds': ['cmd-27'],
            'childId': 'child-1',
          },
        },
      );

      final after =
          await container.read(deviceCommandHistoryProvider('dev-1').future);
      // Mutant: drop command_delivered handling and status stays 'pending'.
      expect(after.single.status, 'delivered');
      expect(api.calls('GET', '/v1/devices/dev-1/commands/history'), hasLength(2));
    });

    test('wsProvider schedules reconnect on /v1/ws-ticket failure and resets retry count on connect', () {
      final src = File('lib/providers/family_provider.dart').readAsStringSync();
      final wsStart = src.indexOf('final wsProvider = FutureProvider<WebSocketChannel?>');
      expect(wsStart, isNonNegative);
      final wsBlock = src.substring(wsStart);

      // Mutant 1: return null without scheduleReconnect() on /v1/ws-ticket catch.
      expect(wsBlock.contains('void scheduleReconnect()'), isTrue);
      final ticketCatch = wsBlock.indexOf("await api.raw.post('/v1/ws-ticket')");
      final catchReconnect = wsBlock.indexOf('scheduleReconnect();', ticketCatch);
      expect(catchReconnect, greaterThan(ticketCatch));

      // Mutant 2: never reset wsRetryCountProvider on channel.ready / incoming frame.
      expect(wsBlock.contains('channel.ready.then'), isTrue);
      expect(
        wsBlock.contains('ref.read(wsRetryCountProvider.notifier).state = 0'),
        isTrue,
      );
    });
  });

  group('Item 27 PendingCommandWatcher & CommandHistoryScreen', () {
    testWidgets('auto-refreshes pending -> delivered -> acked and stops polling once settled',
        (tester) async {
      var reads = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) {
          reads += 1;
          final now = DateTime.now();
          if (reads == 1) {
            return {
              'items': [commandJson('cmd-1', 'lock', 'pending', now)],
            };
          }
          if (reads == 2) {
            return {
              'items': [
                commandJson('cmd-1', 'lock', 'delivered', now, deliveredAt: now),
              ],
            };
          }
          return {
            'items': [
              commandJson(
                'cmd-1',
                'lock',
                'acked',
                now,
                deliveredAt: now,
                ackedAt: now,
              ),
            ],
          };
        },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            const CommandHistoryScreen(childId: 'child-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(reads, 1);
      expect(find.textContaining('Pending'), findsOneWidget);

      // Tick 1 (4s watcher interval): pending -> delivered
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(reads, 2);

      // Tick 2 (4s watcher interval): delivered -> acked (Confirmed)
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(reads, 3);
      // Mutant: remove PendingCommandWatcher from CommandHistoryScreen or stop on 'delivered'
      // and the screen stays stuck on Pending/Delivered with reads == 1.
      expect(find.text('Confirmed by device'), findsOneWidget);

      // Once settled (acked), watcher must stop polling completely.
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
      expect(reads, 3);
    });

    testWidgets('caps fallback polling at maxTicks if command never settles',
        (tester) async {
      var reads = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) {
          reads += 1;
          return {
            'items': [commandJson('cmd-stuck', 'lock', 'pending', DateTime.now())],
          };
        },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            PendingCommandWatcher(
              deviceIds: const ['dev-1'],
              interval: const Duration(milliseconds: 100),
              maxTicks: 3,
              child: Consumer(
                builder: (context, ref, _) {
                  ref.watch(deviceCommandHistoryProvider('dev-1'));
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, 1);

      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.pumpAndSettle();

      // Initial read (1) + maxTicks (3) = 4; must not poll unboundedly.
      expect(reads, 4);
    });

    testWidgets('does not start any timer when all commands are already settled',
        (tester) async {
      var reads = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) {
          reads += 1;
          final now = DateTime.now();
          return {
            'items': [
              commandJson('cmd-done', 'lock', 'acked', now,
                  deliveredAt: now, ackedAt: now),
            ],
          };
        },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            PendingCommandWatcher(
              deviceIds: const ['dev-1'],
              interval: const Duration(milliseconds: 100),
              maxTicks: 5,
              child: Consumer(
                builder: (context, ref, _) {
                  ref.watch(deviceCommandHistoryProvider('dev-1'));
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, 1);

      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(reads, 1);
    });
  });

  test('ChildDetailScreen bonus_time and wind_down invalidate deviceCommandHistoryProvider', () {
    final src =
        File('lib/features/children/child_detail_screen.dart').readAsStringSync();
    final bonusStart = src.indexOf('class _BonusTimeCard');
    final windDownStart = src.indexOf('class _WindDownCard');
    expect(bonusStart, isNonNegative);
    expect(windDownStart, greaterThan(bonusStart));

    final bonusBlock = src.substring(bonusStart, windDownStart);
    final windDownBlock = src.substring(windDownStart);

    // Mutant: omit deviceCommandHistoryProvider invalidation after bonus/wind_down POST.
    expect(
      bonusBlock.contains('ref.invalidate(deviceCommandHistoryProvider(device.id))'),
      isTrue,
    );
    expect(
      windDownBlock.contains('ref.invalidate(deviceCommandHistoryProvider(device.id))'),
      isTrue,
    );
  });
}

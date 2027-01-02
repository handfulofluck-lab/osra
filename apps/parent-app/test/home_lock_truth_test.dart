import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

/// Home says "Paused" only when the child's devices have confirmed the lock, and a child who has only
/// computers gets only the buttons those computers can run (#627).
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> flushHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, dynamic> device(String id, String platform, [Map<String, String>? features]) => {
        'id': id,
        'childId': 'child-1',
        'platform': platform,
        'model': id,
        'osVersion': '1',
        'status': 'online',
        if (features != null)
          'setup': {
            'reportedAt': '2026-12-25T06:00:00.000Z',
            'stale': false,
            'features': features,
            'missing': <String>[],
          },
      };

  Map<String, dynamic> command(String type, String status, int minute) => {
        'id': '$type-$minute',
        'type': type,
        'status': status,
        'createdAt': DateTime.utc(2026, 12, 25, 6, minute).toIso8601String(),
      };

  /// Shows the card. [histories] is what the server answers per device; [answer] is its reply to a command.
  Future<FakeApiClient> pumpCard(
    WidgetTester tester,
    List<Map<String, dynamic>> devices,
    Map<String, List<Map<String, dynamic>>> histories, {
    Map<String, dynamic> Function(String deviceId, String command)? answer,
    Map<String, String> names = const {},
  }) async {
    final me = {...familyMeTwoChildren(), 'devices': devices};
    final api = FakeApiClient({
      ...standardRoutes(familyMe: me),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      for (final d in devices) ...{
        'GET /v1/devices/${d['id']}/commands/history': (_) => {'items': histories[d['id']] ?? const []},
        'POST /v1/devices/${d['id']}/command': (req) => answer!(d['id'] as String, req.body['command'] as String),
      },
    });
    final overview = FamilyOverview.fromJson(me);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        deviceDisplayNameOverridesProvider.overrideWith((ref) => names),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 25, 7)),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: HomeP07ChildCard(child: overview.children.first, overview: overview),
          ),
        ),
      ),
    ));
    await flushHttp(tester);
    await tester.pumpAndSettle();
    return api;
  }

  final lock = find.byKey(const ValueKey('homeActionLock-child-1'));
  final internet = find.byKey(const ValueKey('homeActionPauseInternet-child-1'));
  String state(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('homeChildState-child-1'))).data!;
  Finder onLock(String label) => find.descendant(of: lock, matching: find.text(label));

  Future<void> tapLock(WidgetTester tester) async {
    await tester.ensureVisible(lock);
    await tester.tap(lock);
    await flushHttp(tester);
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('a refused Lock says why and never "Paused"', (tester) async {
    final histories = <String, List<Map<String, dynamic>>>{'phone': []};
    await pumpCard(tester, [device('phone', 'android')], histories, answer: (id, type) {
      histories[id] = [command(type, 'failed', 1)];
      return {'status': 'failed', 'reason': 'lock_screen_unavailable'};
    });
    await tapLock(tester);

    expect(state(tester), isNot('Paused'));
    expect(onLock('Lock'), findsOneWidget);
    expect(find.textContaining("The lock can't hold on your child's device"), findsOneWidget);
    expect(find.textContaining('Sent to phone'), findsNothing);
  });

  testWidgets('a refusal names the device as the parent named it on this phone', (tester) async {
    final histories = <String, List<Map<String, dynamic>>>{'phone': []};
    await pumpCard(
      tester,
      [device('phone', 'android')],
      histories,
      names: {'phone': "Maya's Galaxy"},
      answer: (id, type) {
        histories[id] = [command(type, 'failed', 1)];
        return {'status': 'failed', 'reason': 'not_supported'};
      },
    );
    await tapLock(tester);
    expect(find.textContaining("Lock isn't available on Maya's Galaxy"), findsOneWidget);
  });

  testWidgets('a Lock on its way offers Unlock, and "Paused" waits for the device', (tester) async {
    final histories = <String, List<Map<String, dynamic>>>{'phone': []};
    await pumpCard(tester, [device('phone', 'android')], histories, answer: (id, type) {
      histories[id] = [command(type, 'pending', 1)];
      return {'status': 'pending'};
    });
    await tapLock(tester);

    expect(state(tester), isNot('Paused'));
    expect(onLock('Unlock'), findsOneWidget);
    expect(find.textContaining('Sent to phone'), findsOneWidget);
  });

  testWidgets('a confirmed Lock says "Paused"', (tester) async {
    await pumpCard(tester, [device('phone', 'android')], {'phone': [command('lock', 'acked', 1)]});
    expect(state(tester), 'Paused');
    expect(onLock('Unlock'), findsOneWidget);
  });

  /// The phone had fetched the Unlock but not confirmed it, so the server can't tell what the PIN ended (#2248).
  group('a phone opened with the parent PIN', () {
    Map<String, dynamic> opened({int? until, int? lockedAgain}) => {
          ...device('phone', 'android'),
          'pinOpening': {
            'openedAt': DateTime.utc(2026, 12, 25, 6, 50).toIso8601String(),
            'openUntil': until == null ? null : DateTime.utc(2026, 12, 25, 6, until).toIso8601String(),
            'lockedAgainAt': lockedAgain == null ? null : DateTime.utc(2026, 12, 25, 6, lockedAgain).toIso8601String(),
          },
        };
    final before = [
      {
        ...command('unlock', 'expired', 40),
        'result': {'reason': 'superseded'},
      },
      command('lock', 'acked', 1),
    ];

    /// Mutant: read the whole history -> "Paused" and "Open until" on one card.
    testWidgets('is not "Paused" while it is open, and can be locked', (tester) async {
      for (final until in [65, 51, null]) {
        await pumpCard(tester, [opened(until: until)], {'phone': before});
        expect(state(tester), isNot('Paused'), reason: '$until');
        expect(onLock('Lock'), findsOneWidget, reason: '$until');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('is "Paused" once it locked again', (tester) async {
      await pumpCard(tester, [opened(until: 55, lockedAgain: 55)], {'phone': before});
      expect(state(tester), 'Paused');
      expect(onLock('Unlock'), findsOneWidget);
    });

    testWidgets('a Lock sent after the PIN counts', (tester) async {
      await pumpCard(tester, [opened(until: 65)], {
        'phone': [command('lock', 'pending', 55), ...before],
      });
      expect(state(tester), isNot('Paused'));
      expect(onLock('Unlock'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      await pumpCard(tester, [opened(until: 65)], {
        'phone': [command('lock', 'acked', 55), ...before],
      });
      expect(state(tester), 'Paused');
    });

    testWidgets('with a second phone still locked, only the open one is said to be open', (tester) async {
      await pumpCard(tester, [opened(until: 65), device('tablet', 'android')], {
        'phone': before,
        'tablet': [command('lock', 'acked', 1)],
      });
      expect(state(tester), isNot('Paused'));
      expect(find.byKey(const ValueKey('pinOpening-phone')), findsOneWidget);
      expect(find.byKey(const ValueKey('pinOpening-tablet')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('pinOpening-phone')), matching: find.text('\u2068phone\u2069')), findsOneWidget);
    });
  });

  testWidgets('one device locks and one refuses: not "Paused", but Unlock is offered', (tester) async {
    await pumpCard(tester, [device('phone', 'android'), device('tablet', 'android')], {
      'phone': [command('lock', 'acked', 1)],
      'tablet': [command('lock', 'failed', 1)],
    });
    expect(state(tester), isNot('Paused'));
    expect(onLock('Unlock'), findsOneWidget);
  });

  for (final platform in ['windows', 'macos']) {
    testWidgets('$platform: a child with only a computer gets only what it can do', (tester) async {
      await pumpCard(tester, [device('pc', platform, {'lock_screen': 'unavailable'})], {});
      expect(lock, findsNothing);
      expect(internet, findsNothing);
      expect(find.byKey(const ValueKey('homeActionPlus15-child-1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$platform: Lock and Pause internet come with the computer\'s own report', (tester) async {
      await pumpCard(tester, [device('pc', platform, {'lock_screen': 'ready', 'pause_internet': 'degraded'})], {});
      expect(onLock('Lock'), findsOneWidget);
      expect(internet, findsOneWidget);
    });
  }

  testWidgets('a locked computer that can no longer lock can still be unlocked', (tester) async {
    await pumpCard(tester, [device('pc', 'windows')], {'pc': [command('lock', 'acked', 1)]});
    expect(onLock('Unlock'), findsOneWidget);
  });

  testWidgets('phone and computer: Lock goes only to the one that can', (tester) async {
    final api = await pumpCard(tester, [device('phone', 'android'), device('pc', 'macos')], {},
        answer: (_, __) => {'status': 'pending'});
    await tapLock(tester);
    expect(api.calls('POST', '/v1/devices/phone/command'), hasLength(1));
    expect(api.calls('POST', '/v1/devices/pc/command'), isEmpty);
  });

  testWidgets('a new Lock and its Undo leave out a locked computer that can no longer lock', (tester) async {
    final histories = <String, List<Map<String, dynamic>>>{'pc': [command('lock', 'acked', 1)]};
    final sent = <String>[];
    await pumpCard(tester, [device('phone', 'android'), device('pc', 'macos')], histories, answer: (id, type) {
      sent.add('$id=$type');
      histories[id] = [command(type, 'acked', 2 + sent.length)];
      return {'status': 'pending'};
    });
    await tapLock(tester);
    expect(sent, ['phone=lock']);

    await tester.tap(find.text('Undo'));
    await flushHttp(tester);
    expect(sent, ['phone=lock', 'phone=unlock']);
  });

  testWidgets('Unlock reaches a locked computer that can no longer lock', (tester) async {
    final sent = <String>[];
    await pumpCard(tester, [device('phone', 'android'), device('pc', 'macos')], {
      'phone': [command('lock', 'acked', 1)],
      'pc': [command('lock', 'acked', 1)],
    }, answer: (id, type) {
      sent.add('$id=$type');
      return {'status': 'pending'};
    });
    await tapLock(tester);
    expect(sent, ['phone=unlock', 'pc=unlock']);
  });

  group('a refusal that comes later', () {
    Finder line(String id) => find.byKey(ValueKey('homeLockRefused-$id'));
    Finder inLine(String id, String text) => find.descendant(of: line(id), matching: find.textContaining(text));

    testWidgets('is told under the buttons with its reason, on the device that refused', (tester) async {
      await pumpCard(tester, [device('phone', 'android'), device('tablet', 'android')], {
        'phone': [command('lock', 'acked', 1)],
        'tablet': [
          {
            ...command('lock', 'failed', 1),
            'result': {'reason': 'lock_screen_unavailable'},
          },
        ],
      });
      expect(line('phone'), findsNothing);
      expect(inLine('tablet', 'tablet'), findsOneWidget);
      expect(inLine('tablet', "Lock · Couldn't run on device"), findsOneWidget);
      expect(inLine('tablet', "The lock can't hold on your child's device"), findsOneWidget);
    });

    testWidgets('one device is not named, and an unlock that ran out is told too', (tester) async {
      await pumpCard(tester, [device('phone', 'android')], {
        'phone': [command('unlock', 'expired', 2), command('lock', 'acked', 1)],
      });
      expect(inLine('phone', 'Latest: Unlock · Expired'), findsOneWidget);
      expect(inLine('phone', 'phone'), findsNothing);
      expect(state(tester), 'Paused');
    });

    testWidgets('is not told for an unlock that the parent PIN on the phone made needless', (tester) async {
      await pumpCard(tester, [device('phone', 'android')], {
        'phone': [
          {
            ...command('unlock', 'expired', 2),
            'result': {'reason': 'superseded'},
          },
          command('lock', 'acked', 1),
        ],
      });
      expect(line('phone'), findsNothing);
    });

    // Mutant: skip only `superseded` in `_lateRefusal` -> a Lock replaced by a newer Resume shows a red refusal on Home.
    testWidgets('is not told for a lock replaced by a newer command (#2694)', (tester) async {
      await pumpCard(tester, [device('phone', 'android')], {
        'phone': [
          {
            ...command('lock', 'failed', 2),
            'result': {'reason': 'superseded_by_newer_command'},
          },
          command('resume_internet', 'acked', 3),
        ],
      });
      expect(line('phone'), findsNothing);
    });

    testWidgets('goes when a newer command is on its way, and after a day', (tester) async {
      await pumpCard(tester, [device('phone', 'android'), device('tablet', 'android')], {
        'phone': [command('lock', 'pending', 2), command('lock', 'failed', 1)],
        'tablet': [
          {...command('lock', 'failed', 1), 'createdAt': '2026-12-24T06:59:00.000Z'},
        ],
      });
      expect(line('phone'), findsNothing);
      expect(line('tablet'), findsNothing);
    });
  });

  test('standingLock: an unlock that failed leaves the lock in place', () {
    DeviceCommand c(String type, String status, int minute) => DeviceCommand.fromJson(command(type, status, minute));
    expect(standingLock([c('unlock', 'failed', 2), c('lock', 'acked', 1)]), StandingLock.locked);
    expect(standingLock([c('unlock', 'pending', 2), c('lock', 'acked', 1)]), StandingLock.none);
    expect(standingLock([c('lock', 'expired', 1)]), StandingLock.refused);
    expect(standingLock(const []), StandingLock.none);
  });
}

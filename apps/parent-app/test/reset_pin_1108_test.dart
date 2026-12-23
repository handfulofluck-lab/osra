// #1108: Reset PIN from the Parent app.
//
// Mutants:
// - settle the request from a timer, or from a row missing in the recent list -> Row A / Row B fail.
// - poll without a bound, or read more than once at expiry -> Row A's call counts fail.
// - map `unconfirmed` to the pending look, or drop the `reset_pin` name -> the per-language history rows fail.
// - show a replaced request's late confirmation as success -> the late confirmation rows fail.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/command_history_screen.dart';
import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/features/children/reset_pin_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

const _post = '/v1/devices/dev-1/reset-pin';
const _receipt = '/v1/devices/dev-1/commands/reset-1';
const _history = '/v1/devices/dev-1/commands/history';

/// The server side of one reset: what the by-id read and the recent list answer right now.
class _Server {
  Object? Function()? onPost;
  String status = 'pending';
  String? reason;
  bool superseded = false;
  bool readsFail = false;
  List<Map<String, dynamic>> history = [];
  final expiresAt = DateTime.now().add(const Duration(minutes: 15));

  late final api = FakeApiClient({
    ...standardRoutes(familyMe: familyMeTwoChildren()),
    'POST $_post': (_) =>
        onPost?.call() ??
        {
          'command': {'id': 'reset-1', 'status': 'pending', 'expiresAt': expiresAt.toUtc().toIso8601String()},
        },
    'GET $_receipt': (_) => readsFail
        ? const FakeHttpError(404, {'error': 'command_not_found'})
        : {
            'command': {
              'id': 'reset-1',
              'type': 'reset_pin',
              'status': status,
              'reason': reason,
              'expiresAt': expiresAt.toUtc().toIso8601String(),
              'supersededAt': superseded ? DateTime.now().toUtc().toIso8601String() : null,
            },
          },
    'GET $_history': (_) => {'items': history},
  });

  int get reads => api.calls('GET', _receipt).length;
}

Device _device({String platform = 'android'}) => Device.fromJson({
      'id': 'dev-1',
      'childId': 'child-1',
      'platform': platform,
      'model': 'Pixel 7a',
    });

DeviceCommand _command(String status, {bool superseded = false, String? reason}) => DeviceCommand.fromJson({
      ...commandJson('c', 'reset_pin', status, DateTime.now(), result: reason == null ? null : {'reason': reason}),
      if (superseded) 'supersededAt': DateTime.now().toUtc().toIso8601String(),
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pump(WidgetTester tester, _Server server, Widget home, {Locale locale = const Locale('en')}) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(server.api)],
      child: localizedTestApp(home, locale: locale),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> fill(WidgetTester tester, {String pin = '4729', String? repeat}) async {
    await tester.enterText(find.byKey(const ValueKey('resetPinNew')), pin);
    await tester.enterText(find.byKey(const ValueKey('resetPinRepeat')), repeat ?? pin);
    await tester.enterText(find.byKey(const ValueKey('resetPinPassword')), 'test-password');
    await tester.pump();
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('resetPinSend')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  String status(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('resetPinStatus'))).data!;

  /// Unmounts the screen, so its timers must be gone: the test binding fails on any that is left.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  group('the form', () {
    testWidgets('sends Western digits, the password and no code when MFA is off', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      expect(find.byKey(const ValueKey('resetPinCode')), findsNothing);
      await fill(tester, pin: '٤٧٢٩', repeat: '4729');
      await send(tester);
      expect(server.api.calls('POST', _post).single.body, {'pin': '4729', 'password': 'test-password'});
      expect(status(tester), en.resetPinWaiting);
      expect(find.byKey(const ValueKey('resetPinTryAgain')), findsNothing, reason: 'no second request while one is open');
      await close(tester);
    });

    testWidgets('a PIN the phone would refuse, or a mismatch, sends nothing', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      for (final (pin, repeat, message) in [
        ('123', '123', en.resetPinRule),
        ('123456789', '123456789', en.resetPinRule),
        ('12a4', '12a4', en.resetPinRule),
        ('7777', '7777', en.resetPinWeak),
        ('1234', '1234', en.resetPinWeak),
        ('4729', '4728', en.resetPinMismatch),
      ]) {
        await fill(tester, pin: pin, repeat: repeat);
        await send(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('resetPinError'))).data, message, reason: pin);
      }
      expect(server.api.calls('POST', _post), isEmpty);
    });

    testWidgets('each refusal has its own words, and keeps the form', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      await fill(tester);
      for (final (code, error, message) in [
        (401, {'error': 'reauth_failed'}, en.resetPinWrongProof),
        (401, {'error': 'mfa_reenroll_required'}, en.authMfaReenrollRequired),
        (409, {'error': 'command_not_supported'}, en.resetPinNotSupported),
        (409, {'error': 'capability_unknown'}, en.resetPinCannotCheck),
        (409, {'error': 'device_not_paired'}, en.resetPinNotPaired),
        (409, {'error': 'recent_account_change', 'retryAt': '2026-12-24T08:00:00Z'}, 'sign-in codes changed recently'),
        (429, {'error': 'pin_reset_limit', 'retryAfterSeconds': 1200}, 'Too many PIN resets'),
        (429, {'error': 'Too Many Requests'}, 'too many requests right now'),
        (400, {'error': 'pin_weak'}, en.resetPinWeak),
      ]) {
        server.onPost = () => FakeHttpError(code, error);
        await send(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('resetPinError'))).data, contains(message), reason: '$error');
        expect(find.byKey(const ValueKey('resetPinStatus')), findsNothing);
      }
      expect(server.reads, 0);
    });

    testWidgets('an iPhone, Windows or Mac says it is not supported yet, and offers no form', (tester) async {
      for (final platform in ['ios', 'windows', 'macos']) {
        final server = _Server();
        await pump(tester, server, ResetPinScreen(key: ValueKey(platform), device: _device(platform: platform)));
        expect(find.text(en.resetPinNotSupported), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
      }
    });

    testWidgets('the device menu opens it', (tester) async {
      final server = _Server();
      await pump(tester, server, const ChildDetailScreen(childId: 'child-1'));
      await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('resetPinMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(find.byType(ResetPinScreen), findsOneWidget);
      await close(tester);
    });
  });

  group('following the request', () {
    Future<_Server> sent(WidgetTester tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      await fill(tester);
      await send(tester);
      return server;
    }

    testWidgets('confirmed, and refused by the phone', (tester) async {
      var server = await sent(tester);
      server.status = 'acked';
      await tester.pump(ResetPinScreen.pollEvery);
      await tester.pump(const Duration(milliseconds: 50));
      expect(status(tester), en.resetPinChanged);
      await close(tester);

      server = await sent(tester);
      server
        ..status = 'failed'
        ..reason = 'pin_write_failed';
      await tester.pump(ResetPinScreen.pollEvery);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(en.commandRefusedPinNotChanged), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('resetPinTryAgain')));
      await tester.pump();
      expect(find.byKey(const ValueKey('resetPinSend')), findsOneWidget);
      expect(server.api.calls('POST', _post), hasLength(1), reason: 'trying again never sends by itself');
      await close(tester);
    });

    for (final (end, title, detail) in [
      ('expired', en.resetPinNotDelivered, en.resetPinNotDeliveredDetail),
      ('unconfirmed', en.resetPinUnconfirmed, en.resetPinUnconfirmedDetail),
    ]) {
      testWidgets('Row A: 15 minutes open, bounded checks, one read at the end -> $end', (tester) async {
        final server = await sent(tester);
        server.status = end == 'unconfirmed' ? 'delivered' : 'pending';
        for (var i = 0; i < 30; i++) {
          await tester.pump(ResetPinScreen.pollEvery);
        }
        expect(server.reads, ResetPinScreen.maxPolls);
        await tester.pump(const Duration(minutes: 12, seconds: 30));
        expect(server.reads, ResetPinScreen.maxPolls, reason: 'silent until the request ends');
        expect(status(tester), en.resetPinWaiting);

        server.status = end;
        await tester.pump(const Duration(minutes: 1));
        await tester.pump(const Duration(milliseconds: 50));
        expect(server.reads, ResetPinScreen.maxPolls + 1);
        expect(status(tester), title);
        expect(find.text(detail), findsOneWidget);
        expect(find.byKey(const ValueKey('resetPinTryAgain')), findsOneWidget);
        await tester.pump(const Duration(hours: 1));
        expect(server.reads, ResetPinScreen.maxPolls + 1);
        expect(server.api.calls('POST', _post), hasLength(1), reason: 'never sent again by itself');
        await close(tester);
      });
    }

    testWidgets('a read that fails at the end leaves the outcome unknown, with Check again', (tester) async {
      final server = await sent(tester);
      server.readsFail = true;
      await tester.pump(const Duration(minutes: 16));
      await tester.pump(const Duration(milliseconds: 50));
      expect(status(tester), en.resetPinUnknown);

      server
        ..readsFail = false
        ..status = 'acked';
      await tester.tap(find.byKey(const ValueKey('resetPinCheckAgain')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(status(tester), en.resetPinChanged);
      await close(tester);
    });

    testWidgets('coming back to the app reads once while open, and never after', (tester) async {
      final server = await sent(tester);
      await tester.pump(const Duration(minutes: 2));
      final before = server.reads;
      Future<void> resume() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      await resume();
      expect(server.reads, before + 1);
      server.status = 'acked';
      await resume();
      expect(status(tester), en.resetPinChanged);
      await resume();
      expect(server.reads, before + 2);
      await close(tester);
    });

    for (final end in ['pending', 'delivered', 'acked', 'failed']) {
      testWidgets('Row B: pushed out of the recent list by 100 newer commands -> $end by id', (tester) async {
        final server = await sent(tester);
        server.history = [
          for (var i = 0; i < 100; i++) commandJson('other-$i', 'lock', 'acked', DateTime.now()),
        ];
        ProviderScope.containerOf(tester.element(find.byType(ResetPinScreen)))
            .invalidate(deviceCommandHistoryProvider('dev-1'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(status(tester), en.resetPinWaiting, reason: 'a missing row settles nothing');

        server.status = end;
        await tester.pump(ResetPinScreen.pollEvery);
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          status(tester),
          switch (end) {
            'acked' => en.resetPinChanged,
            'failed' => en.statusFailed,
            _ => en.resetPinWaiting,
          },
        );
        await close(tester);
      });
    }

    testWidgets("an older request's late confirmation does not settle this one", (tester) async {
      final server = await sent(tester);
      server.history = [
        commandJson('reset-1', 'reset_pin', 'pending', DateTime.now()),
        {
          ...commandJson('reset-0', 'reset_pin', 'acked', DateTime.now(), ackedAt: DateTime.now()),
          'supersededAt': DateTime.now().toUtc().toIso8601String(),
        },
      ];
      ProviderScope.containerOf(tester.element(find.byType(ResetPinScreen)))
          .invalidate(deviceCommandHistoryProvider('dev-1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(status(tester), en.resetPinWaiting);

      server.superseded = true;
      server.status = 'acked';
      await tester.pump(ResetPinScreen.pollEvery);
      await tester.pump(const Duration(milliseconds: 50));
      expect(status(tester), en.resetPinReplaced, reason: 'replaced from another phone: its confirmation is not success');
      await close(tester);
    });

    testWidgets('reopening while a request is open shows it instead of the form', (tester) async {
      final server = _Server()..history = [commandJson('reset-1', 'reset_pin', 'delivered', DateTime.now())];
      await pump(tester, server, ResetPinScreen(device: _device()));
      expect(status(tester), en.resetPinWaiting);
      await close(tester);
    });
  });

  test('a replaced request reads as replaced whatever became of it', () {
    for (final s in ['pending', 'delivered', 'acked', 'failed', 'expired', 'unconfirmed']) {
      expect(resetPinStateOf(_command(s, superseded: true)), ResetPinState.replaced, reason: s);
      expect(commandIcon(_command(s, superseded: true)), isNot(commandStatusIcon('acked')), reason: s);
    }
  });

  for (final code in kSupportedLanguageCodes) {
    testWidgets('history ($code): unconfirmed reads differently from waiting and from not delivered', (tester) async {
      final server = _Server();
      final sentAt = DateTime.now().subtract(const Duration(minutes: 16));
      server.history = [
        commandJson('waiting', 'reset_pin', 'pending', DateTime.now()),
        commandJson('unconfirmed', 'reset_pin', 'unconfirmed', sentAt, deliveredAt: sentAt),
        commandJson('expired', 'reset_pin', 'expired', sentAt),
      ];
      await pump(tester, server, const CommandHistoryScreen(childId: 'child-1'), locale: Locale(code));
      final l10n = lookupAppLocalizations(Locale(code));
      expect(l10n.commandType('reset_pin'), isNot('reset pin'));
      expect(find.text(l10n.commandType('reset_pin')), findsNWidgets(3));
      for (final (text, icon) in [
        (l10n.resetPinWaiting, Icons.schedule),
        (l10n.resetPinUnconfirmed, Icons.help_outline),
        (l10n.resetPinNotDelivered, Icons.history_toggle_off),
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
        expect(find.byIcon(icon), findsOneWidget, reason: '$icon');
      }
      await close(tester);
    });

    testWidgets('the form fits 320 px at 2x text ($code)', (tester) async {
      final server = _Server();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(tester, server, ResetPinScreen(device: _device()), locale: Locale(code));
      tester.view.physicalSize = const Size(320, 568);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(const ValueKey('resetPinSend')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

// #1108: Reset PIN from the Parent app.
//
// Mutants:
// - settle the request from a timer, or from a row missing in the recent list -> Row A / Row B fail.
// - poll without a bound, or read more than once at expiry -> Row A's call counts fail.
// - map `unconfirmed` to the pending look, or drop the `reset_pin` name -> the per-language history rows fail.
// - put a PIN mistake above the button again, or drop its focus -> the refused-PIN and 200% text rows fail.
// - show a replaced request's late confirmation as success -> the late confirmation rows fail.
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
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

  TextField textField(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(ValueKey(key)));

  Widget scaled(Widget child) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
          child: child,
        ),
      );

  // The UI/UX Bureau's pictures (#2022): 320 px, 200% text. Written only when OSRA_FRAME_DIR is set.
  group('frames', () {
    setUpAll(loadFrameFonts);
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final (name, dark, height) in [
        ('form', false, 1250.0),
        ('form', true, 1250.0),
        ('field_error', false, 1250.0),
        ('waiting', false, 640.0),
        ('changed', false, 640.0),
        ('not_delivered', false, 640.0),
        ('unconfirmed', false, 800.0),
        ('unconfirmed', true, 800.0),
      ]) {
        final file = 'reset_pin_${name}_${locale.languageCode}_${dark ? 'dark' : 'light'}_320_200.png';
        testWidgets(file, (tester) async {
          tester.view.physicalSize = Size(320, height);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final server = _Server();
          await tester.pumpWidget(RepaintBoundary(
            key: const ValueKey('frameRoot'),
            child: ProviderScope(
              overrides: [apiClientProvider.overrideWithValue(server.api)],
              child: localizedTestApp(
                scaled(ResetPinScreen(device: _device())),
                locale: locale,
                theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          if (name != 'form') {
            await fill(tester, pin: name == 'field_error' ? '7777' : '4729');
            await tester.ensureVisible(find.byKey(const ValueKey('resetPinSend')));
            await send(tester);
          }
          final end = switch (name) {
            'changed' => 'acked',
            'not_delivered' => 'expired',
            'unconfirmed' => 'unconfirmed',
            _ => null,
          };
          if (end != null) {
            server.status = end;
            await tester.pump(ResetPinScreen.pollEvery);
          }
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull);
          if (end != null || name == 'waiting') {
            // Centered on the first line of the title, and grown with the text.
            final icon = find.descendant(of: find.byKey(const ValueKey('resetPinIcon')), matching: find.byType(Icon));
            expect(tester.getSize(icon).height, 40);
            final title = find.byKey(const ValueKey('resetPinStatus'));
            final line = tester
                .renderObject<RenderParagraph>(find.descendant(of: title, matching: find.byType(RichText)))
                .getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 4), boxHeightStyle: BoxHeightStyle.max)
                .first;
            final firstLine = tester.getTopLeft(title).dy + (line.top + line.bottom) / 2;
            expect(tester.getCenter(icon).dy, moreOrLessEquals(firstLine, epsilon: 4));
          }
          await maybeCaptureFrame(tester, file);
          await close(tester);
        });
      }
    }
  });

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
      for (final (pin, repeat, message, wrong, right) in [
        ('123', '123', en.resetPinRule, 'resetPinNew', 'resetPinRepeat'),
        ('12a4', '12a4', en.resetPinRule, 'resetPinNew', 'resetPinRepeat'),
        ('7777', '7777', en.resetPinWeak, 'resetPinNew', 'resetPinRepeat'),
        ('1234', '1234', en.resetPinWeak, 'resetPinNew', 'resetPinRepeat'),
        ('4729', '4728', en.resetPinMismatch, 'resetPinRepeat', 'resetPinNew'),
      ]) {
        await fill(tester, pin: pin, repeat: repeat);
        await send(tester);
        // The mistake is named under its own field, which takes the focus; the space above the button stays empty.
        expect(textField(tester, wrong).decoration!.errorText, message, reason: pin);
        expect(textField(tester, wrong).focusNode!.hasFocus, isTrue, reason: pin);
        expect(textField(tester, right).decoration!.errorText, isNull, reason: pin);
        expect(find.byKey(const ValueKey('resetPinError')), findsNothing, reason: pin);
      }
      await fill(tester);
      expect(textField(tester, 'resetPinRepeat').decoration!.errorText, isNull, reason: 'typing clears it');
      expect(server.api.calls('POST', _post), isEmpty);
    });

    testWidgets('at 320 px and 200% text the field with the mistake is scrolled into view', (tester) async {
      final server = _Server();
      await pump(tester, server, scaled(ResetPinScreen(device: _device())));
      tester.view.physicalSize = const Size(320, 640);
      await tester.pumpAndSettle();
      await fill(tester, pin: '7777');
      await tester.ensureVisible(find.byKey(const ValueKey('resetPinSend')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('resetPinSend')));
      await tester.pumpAndSettle();
      expect(find.text(en.resetPinWeak).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('at 200% text nothing touches: 24 px above the first field, 16 px after a helper', (tester) async {
      final server = _Server();
      await pump(tester, server, scaled(ResetPinScreen(device: _device())));
      double top(String text) => tester.getRect(find.text(text)).top;
      double bottom(String text) => tester.getRect(find.text(text)).bottom;
      expect(top(en.resetPinNew) - bottom(en.resetPinIntro), greaterThanOrEqualTo(20));
      expect(top(en.resetPinRepeat) - bottom(en.resetPinRule), greaterThanOrEqualTo(12));
    });

    testWidgets('the PIN fields stop at 8 digits', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      await fill(tester, pin: '472947294');
      expect(textField(tester, 'resetPinNew').controller!.text, '47294729');
      expect(textField(tester, 'resetPinRepeat').controller!.text, '47294729');
    });

    // #2521: Reset PIN uses accountPasswordLabel + accountPasswordNotPin helper, hidden while wrong-password error stands.
    testWidgets('#2521 shows account password label and hides helper while a refused-password error stands',
        (tester) async {
      final server = _Server()..onPost = () => const FakeHttpError(401, {'error': 'reauth_failed'});
      await pump(tester, server, ResetPinScreen(device: _device()));
      expect(find.text(en.accountPasswordLabel), findsOneWidget);
      expect(find.text(en.passwordLabel), findsNothing);
      expect(find.text(en.accountPasswordNotPin), findsOneWidget);

      await fill(tester);
      await send(tester);
      expect(find.byKey(const ValueKey('resetPinError')), findsOneWidget);
      expect(find.text(en.accountPasswordNotPin), findsNothing,
          reason: 'helper line must be hidden while the refused-password error stands');
      await close(tester);
    });

    testWidgets('the PIN and the password can each be shown, and are hidden again after sending', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      await fill(tester);
      expect(textField(tester, 'resetPinNew').obscureText, isTrue);
      expect(textField(tester, 'resetPinPassword').obscureText, isTrue);
      await tester.tap(find.byTooltip(en.showPin));
      await tester.pump();
      expect(textField(tester, 'resetPinNew').obscureText, isFalse);
      expect(textField(tester, 'resetPinPassword').obscureText, isTrue);
      await tester.tap(find.byTooltip(en.showPassword));
      await tester.pump();
      expect(textField(tester, 'resetPinPassword').obscureText, isFalse);
      expect(find.byTooltip(en.hidePin), findsOneWidget);

      await send(tester);
      server
        ..status = 'failed'
        ..reason = 'pin_write_failed';
      await tester.pump(ResetPinScreen.pollEvery);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('resetPinTryAgain')));
      await tester.pump();
      expect(textField(tester, 'resetPinNew').obscureText, isTrue);
      expect(textField(tester, 'resetPinPassword').obscureText, isTrue);
      await close(tester);
    });

    testWidgets('each refusal has its own words, and keeps the form', (tester) async {
      final server = _Server();
      await pump(tester, server, ResetPinScreen(device: _device()));
      await fill(tester);
      for (final (code, error, message) in [
        (401, {'error': 'reauth_failed'}, en.resetPinWrongProof),
        (409, {'error': 'command_not_supported'}, en.resetPinNotSupported),
        (409, {'error': 'capability_unknown'}, en.resetPinCannotCheck),
        (409, {'error': 'device_not_paired'}, en.resetPinNotPaired),
        (409, {'error': 'recent_account_change', 'retryAt': '2026-12-24T08:00:00Z'}, 'sign-in codes changed recently'),
        (429, {'error': 'pin_reset_limit', 'retryAfterSeconds': 1200}, 'Too many PIN resets'),
        (428, {'error': 'not_yet_available'}, "OSRA isn't available for this child yet."),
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

    testWidgets('an iPhone gets the same form as an Android phone', (tester) async {
      await pump(tester, _Server(), ResetPinScreen(device: _device(platform: 'ios')));
      expect(find.text(en.resetPinNotSupported), findsNothing);
      expect(find.byType(TextField), findsWidgets);
      final hint = tester.getBottomLeft(find.text(en.resetPinOpenIphone(en.commandResetPin))).dy;
      expect(hint, lessThan(tester.getTopLeft(find.byKey(const ValueKey('resetPinSend'))).dy), reason: 'before Send');
      await close(tester);
    });

    testWidgets('an Android phone is not asked to be opened first', (tester) async {
      await pump(tester, _Server(), ResetPinScreen(device: _device()));
      expect(find.byKey(const ValueKey('resetPinOpenIphone')), findsNothing);
      await close(tester);
    });

    testWidgets('a Windows or Mac computer says it is not supported yet, and offers no form', (tester) async {
      for (final platform in ['windows', 'macos']) {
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
        // "Couldn't confirm" asks to try the PIN on the phone first, so its button has another name and look.
        final button = find.byKey(const ValueKey('resetPinTryAgain'));
        expect(tester.widget(button), end == 'unconfirmed' ? isA<OutlinedButton>() : isA<FilledButton>());
        expect(find.descendant(of: button, matching: find.text(end == 'unconfirmed' ? en.commandResetPin : en.tryAgain)),
            findsOneWidget);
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

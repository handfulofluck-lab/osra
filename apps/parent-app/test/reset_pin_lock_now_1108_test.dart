// #1108: a phone that is still open from an unlock with the old PIN, on the page after the reset.
//
// Mutants:
// - show it before the change is confirmed, or for a phone that locked again -> the "not shown" rows fail.
// - keep it after the opening ended -> the end, the answered Lock and the later unlock rows fail.
// - judge the end by this phone's clock -> the server clock row fails.
// - forget when the phone was opened -> the row opened only after the new PIN fails.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/reset_pin_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

const _command = '/v1/devices/dev-1/command';
const _words = ValueKey('resetPinStillOpen');
const _lock = ValueKey('resetPinLockNow');

/// Alex's phone, and what the server says about it.
class _Phone {
  String reset = 'acked';
  Map<String, dynamic>? opening;
  bool awaitingRestart = false;

  /// How far this phone's clock is behind the server's.
  Duration serverAhead = Duration.zero;
  Object? lockAnswer = {'id': 'lock-1', 'status': 'pending'};

  /// The phone confirmed the new PIN now; [ago] says how long before that it was opened.
  void open({Duration? left, Duration ago = const Duration(minutes: 5)}) => opening = {
        'openedAt': DateTime.now().subtract(ago).toUtc().toIso8601String(),
        'openUntil': left == null ? null : DateTime.now().add(left).toUtc().toIso8601String(),
        'lockedAgainAt': null,
      };

  Map<String, dynamic> _me() {
    final base = familyMeTwoChildren();
    return {
      ...base,
      'devices': [
        for (final d in (base['devices'] as List).cast<Map<String, dynamic>>())
          d['id'] == 'dev-1' ? {...d, 'pinOpening': opening, if (awaitingRestart) 'awaitingRestart': true} : d,
      ],
    };
  }

  Map<String, dynamic> _row(String status) => {
        'id': 'reset-1',
        'type': 'reset_pin',
        'status': status,
        if (status == 'acked') 'ackedAt': DateTime.now().toUtc().toIso8601String(),
        'expiresAt': DateTime.now().add(const Duration(minutes: 15)).toUtc().toIso8601String(),
      };

  late final api = FakeApiClient({
    ...standardRoutes(),
    'GET /v1/family/me': (_) => _me(),
    'POST /v1/devices/dev-1/reset-pin': (_) => {'command': _row('pending')},
    'GET /v1/devices/dev-1/commands/reset-1': (_) =>
        FakeDated({'command': _row(reset)}, DateTime.now().add(serverAhead)),
    'GET /v1/devices/dev-1/commands/history': (_) => {'items': <dynamic>[]},
    'POST $_command': (_) => lockAnswer,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Sends a reset and lets the phone answer with [_Phone.reset].
  Future<void> afterReset(
    WidgetTester tester,
    _Phone phone, {
    Locale locale = const Locale('en'),
    double textScale = 1,
    Size size = const Size(400, 1600),
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final device = Device.fromJson({'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Pixel 7a'});
    await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('frameRoot'),
      child: ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(phone.api)],
        child: localizedTestApp(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: ResetPinScreen(device: device),
            ),
          ),
          locale: locale,
          theme: theme,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    for (final field in ['resetPinNew', 'resetPinRepeat']) {
      await tester.enterText(find.byKey(ValueKey(field)), '4729');
    }
    await tester.enterText(find.byKey(const ValueKey('resetPinPassword')), 'test-password');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('resetPinSend')));
    await tester.tap(find.byKey(const ValueKey('resetPinSend')));
    await settle(tester);
    await tester.pump(ResetPinScreen.pollEvery);
    await settle(tester);
  }

  Future<void> reloadFamily(WidgetTester tester) async {
    ProviderScope.containerOf(tester.element(find.byType(ResetPinScreen))).invalidate(familyProvider);
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }

  testWidgets('open until a parent locks it: says so, and sends the normal Lock once', (tester) async {
    final phone = _Phone()..open();
    await afterReset(tester, phone);
    expect(find.text(en.resetPinChanged), findsOneWidget);
    expect(find.text(en.resetPinStillOpen(firstStrongIsolate('Alex'))), findsOneWidget);

    await tester.tap(find.byKey(_lock));
    await settle(tester);
    expect(phone.api.calls('POST', _command).single.body, {'command': 'lock'});
    expect(find.text(en.commandQueued(en.commandLock, 'Pixel 7a')), findsOneWidget);
    expect(find.byKey(_words), findsOneWidget, reason: 'the phone has not answered yet');

    // The phone confirmed the Lock, so the server closed the opening.
    phone.opening = null;
    await reloadFamily(tester);
    expect(find.byKey(_words), findsNothing);
    expect(find.byKey(_lock), findsNothing);

    // Opened again, now with the new PIN: "opened with the old PIN" would be wrong.
    phone.open();
    await reloadFamily(tester);
    expect(find.byKey(_words), findsNothing);
    await close(tester);
  });

  testWidgets('a Lock the server refuses says why, and the button stays', (tester) async {
    final phone = _Phone()..open();
    phone.lockAnswer = {'status': 'failed', 'reason': 'unsupported_command'};
    await afterReset(tester, phone);
    await tester.tap(find.byKey(_lock));
    await settle(tester);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text(en.commandQueued(en.commandLock, 'Pixel 7a')), findsNothing);
    expect(find.byKey(_lock), findsOneWidget);
    await close(tester);
  });

  testWidgets('with a chosen time it goes by itself when the time is over', (tester) async {
    await afterReset(tester, _Phone()..open(left: const Duration(minutes: 10)));
    expect(find.byKey(_words), findsOneWidget);
    await tester.pump(const Duration(minutes: 9));
    expect(find.byKey(_words), findsOneWidget);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(find.byKey(_words), findsNothing);
    await close(tester);
  });

  testWidgets("the end is judged by the server's clock, not by this phone's", (tester) async {
    // This phone is an hour behind: by its own clock the opening would seem to last 10 more minutes.
    final over = _Phone()
      ..serverAhead = const Duration(hours: 1)
      ..open(left: const Duration(minutes: 10));
    await afterReset(tester, over);
    expect(find.byKey(_words), findsNothing);
    await close(tester);

    // And an hour ahead: by its own clock it would seem to be over.
    final open = _Phone()
      ..serverAhead = const Duration(hours: -1)
      ..open(left: const Duration(minutes: -10));
    await afterReset(tester, open);
    expect(find.byKey(_words), findsOneWidget);
    await close(tester);
  });

  final notShown = <(String, void Function(_Phone))>[
    ('was never opened', (p) {}),
    ('ran out of its time and has not reported yet', (p) => p.open(left: const Duration(minutes: -1))),
    // Locked and opened again before this page first read the family: that was the new PIN.
    ('was opened only after the new PIN', (p) => p.open(ago: const Duration(minutes: -1))),
    ('locked again by itself', (p) {
      p.open(left: const Duration(minutes: 10));
      p.opening!['lockedAgainAt'] = DateTime.now().toUtc().toIso8601String();
    }),
    ('waits for a restart', (p) => p
      ..open()
      ..awaitingRestart = true),
    ('has not confirmed the PIN', (p) => p
      ..open()
      ..reset = 'pending'),
    ('could not say whether the PIN changed', (p) => p
      ..open()
      ..reset = 'unconfirmed'),
    ('refused the PIN', (p) => p
      ..open()
      ..reset = 'failed'),
  ];
  for (final (what, set) in notShown) {
    testWidgets('not shown for a phone that $what', (tester) async {
      final phone = _Phone();
      set(phone);
      await afterReset(tester, phone);
      expect(find.byKey(_words), findsNothing);
      expect(find.byKey(_lock), findsNothing);
      await close(tester);
    });
  }

  // The bureaus' pictures. Written only when OSRA_FRAME_DIR is set.
  for (final code in kSupportedLanguageCodes) {
    testWidgets('fits 320 px at 200% text ($code)', (tester) async {
      await afterReset(
        tester,
        _Phone()..open(),
        locale: Locale(code),
        textScale: 2,
        size: const Size(320, 800),
        theme: withFrameFonts(AppTheme.light),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byKey(_lock), findsOneWidget);
      await maybeCaptureFrame(tester, 'reset_pin_lock_now_${code}_320_200.png');
      await close(tester);
    });
  }
}

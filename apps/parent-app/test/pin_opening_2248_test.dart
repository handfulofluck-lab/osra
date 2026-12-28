import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/pin_opening_notice.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #2248: a phone was opened with the parent PIN for a time the parent chose there.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const notice = ValueKey('pinOpening-dev-1');
  final en = lookupAppLocalizations(const Locale('en'));
  final opened = DateTime(2026, 12, 25, 18, 5);
  final until = DateTime(2026, 12, 25, 18, 20);
  var now = opened;

  Map<String, dynamic> opening({bool timed = true, DateTime? lockedAgainAt}) => {
        'openedAt': opened.toUtc().toIso8601String(),
        'openUntil': timed ? until.toUtc().toIso8601String() : null,
        'lockedAgainAt': lockedAgainAt?.toUtc().toIso8601String(),
      };

  Map<String, dynamic> me(Map<String, dynamic>? pin, {bool waiting = false}) {
    final base = familyMeTwoChildren(alexPlatform: 'android', alexModel: 'Pixel 7a');
    return {
      ...base,
      'devices': [
        for (final d in (base['devices'] as List).cast<Map<String, dynamic>>())
          d['id'] == 'dev-1'
              ? {...d, 'status': 'online', 'pinOpening': pin, if (waiting) 'awaitingRestart': true}
              : d,
      ],
    };
  }

  /// The history the server writes: the Lock, the PIN's Unlock, and the return.
  List<Map<String, dynamic>> history({bool returned = false}) => [
        for (final (id, type, at) in [
          if (returned) ('c3', 'lock', until),
          ('c2', 'unlock', opened),
          ('c1', 'lock', opened.subtract(const Duration(hours: 1))),
        ])
          {
            'id': id, 'deviceId': 'dev-1', 'type': type, 'status': 'acked', 'attempts': 0,
            'createdAt': at.toUtc().toIso8601String(), 'ackedAt': at.toUtc().toIso8601String(),
          },
      ];

  Future<void> pump(WidgetTester tester, Widget screen, Map<String, dynamic> family,
      {Locale locale = const Locale('en'), double textScale = 1, bool dark = false, bool hours24 = true, bool returned = false}) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family,
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': history(returned: returned)},
    });
    tester.view.physicalSize = Size(textScale == 1 ? 400 : 320, 1800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api), clockProvider.overrideWithValue(() => now)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (context, body) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: hours24),
          child: RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        ),
        home: screen,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Finder inNotice(String text) => find.descendant(of: find.byKey(notice), matching: find.textContaining(text));

  setUp(() => now = opened.add(const Duration(minutes: 1)));

  for (final (name, screen) in [
    ('Home', const DashboardScreen()),
    ('the new Home', const HomeP07Screen()),
    ('the child page', const ChildDetailScreen(childId: 'child-1')),
  ]) {
    testWidgets('$name: until when the phone is open, and how it was opened', (tester) async {
      await pump(tester, screen, me(opening()));
      expect(inNotice('18:20'), findsOneWidget);
      expect(inNotice(en.pinOpenedWithPin), findsOneWidget);
    });
    testWidgets('$name: nothing for a phone nobody opened with the PIN', (tester) async {
      await pump(tester, screen, me(null));
      expect(find.byKey(notice), findsNothing);
    });
  }

  testWidgets('without an end it says that a parent locks it again', (tester) async {
    await pump(tester, const HomeP07Screen(), me(opening(timed: false)));
    expect(inNotice(en.pinOpenUntilParentLocks), findsOneWidget);
  });

  testWidgets('the time follows the 12 hour clock', (tester) async {
    await pump(tester, const HomeP07Screen(), me(opening()), hours24: false);
    expect(inNotice('6:20'), findsOneWidget);
    expect(inNotice('18:20'), findsNothing);
  });

  // Mutants: keep "Open until 18:20" after it; change only when something else redraws the page.
  testWidgets('five minutes after the end without a report it says so, by itself', (tester) async {
    await pump(tester, const HomeP07Screen(), me(opening()));
    now = until.add(const Duration(minutes: 4));
    await tester.pump(const Duration(minutes: 18));
    expect(inNotice('Not confirmed yet'), findsNothing);
    now = until.add(const Duration(minutes: 5));
    await tester.pump(const Duration(minutes: 6));
    expect(inNotice('Not confirmed yet'), findsOneWidget);
    expect(inNotice(en.pinOpenedWithPin), findsNothing);
  });

  testWidgets('the button is Lock while it is open and Unlock once the phone locked again', (tester) async {
    await pump(tester, const HomeP07Screen(), me(opening()));
    // The second child of the made-up family always offers Lock.
    expect(find.text(en.homeLockAllDevices), findsNWidgets(2));
    expect(find.text(en.homeUnlockAllDevices), findsNothing);
    now = until.add(const Duration(minutes: 1));
    await tester.pumpWidget(const SizedBox());
    await pump(tester, const HomeP07Screen(), me(opening(lockedAgainAt: until)), returned: true);
    expect(inNotice('Locked again at'), findsOneWidget);
    expect(find.text(en.homeUnlockAllDevices), findsOneWidget);
    expect(find.text(en.homeLockAllDevices), findsOneWidget);
  });

  testWidgets('a device that has not come back shows only that', (tester) async {
    await pump(tester, const HomeP07Screen(), me(opening(), waiting: true));
    expect(find.byKey(notice), findsNothing);
  });

  test('the state by the clock', () {
    PinOpeningState at(DateTime now, {DateTime? until, DateTime? locked}) =>
        pinOpeningState(PinOpening(openUntil: until, lockedAgainAt: locked), now);
    expect(pinOpeningState(null, now), PinOpeningState.none);
    expect(at(until.add(const Duration(minutes: 5, seconds: -1)), until: until), PinOpeningState.open);
    expect(at(until.add(const Duration(minutes: 5)), until: until), PinOpeningState.unconfirmed);
    expect(at(until.add(const Duration(days: 9))), PinOpeningState.open);
    expect(at(until, until: until, locked: until), PinOpeningState.lockedAgain);
    expect(at(until.add(const Duration(hours: 24)), until: until, locked: until), PinOpeningState.none);
  });

  test('renaming the phone keeps it, and a broken answer is none', () {
    final device = Device.fromJson({'id': 'd', 'pinOpening': opening()});
    expect(device.withDisplayName('Maya').pinOpening?.openUntil, until.toUtc());
    expect(Device.fromJson({'id': 'd', 'pinOpening': 'x'}).pinOpening, isNull);
    expect(Device.fromJson({'id': 'd'}).pinOpening, isNull);
  });

  testWidgets('the alert says for how long, and nothing on an older server', (tester) async {
    Future<void> show(Map<String, dynamic> metadata) async {
      final alert = Alert.fromJson({
        'id': 'a1', 'childId': 'child-1', 'severity': 'warning', 'category': 'tamper', 'title': 'Unlocked with the parent PIN',
        'body': 'Pixel 7a was unlocked with the parent PIN.', 'acknowledged': false, 'createdAt': opened.toUtc().toIso8601String(),
        'metadata': {'type': 'unlocked_by_parent_pin', ...metadata},
      });
      await tester.pumpWidget(const SizedBox());
      await pump(tester, AlertDetailScreen(alertId: 'a1', initialAlert: alert, nowProvider: () => now), me(null));
    }

    const line = ValueKey('alertDetailPinOpenUntil');
    await show({'openUntil': until.toUtc().toIso8601String()});
    expect(tester.widget<Text>(find.byKey(line)).data, contains('18:20'));
    await show({'openUntil': null});
    expect(tester.widget<Text>(find.byKey(line)).data, en.pinOpenUntilParentLocks);
    await show({});
    expect(find.byKey(line), findsNothing);
  });

  // The pictures for the Bureaus, and no text cut or overflowing at the largest size.
  for (final locale in AppLocalizations.supportedLocales) {
    for (final (size, dark) in [(1.0, false), (1.0, true), (2.0, false), (2.0, true)]) {
      final shown = locale.languageCode == 'en' || locale.languageCode == 'ar';
      if (!shown && (size == 1 || dark)) continue;
      for (final (state, minute, pin) in [
        ('open', 1, opening()),
        ('parent', 1, opening(timed: false)),
        ('again', 16, opening(lockedAgainAt: until)),
        ('unconfirmed', 30, opening()),
      ]) {
        for (final (page, screen) in [('home', const HomeP07Screen()), ('child', const ChildDetailScreen(childId: 'child-1'))]) {
          if (page == 'child' && !(shown && state == 'open')) continue;
          final name = '$page-$state-$locale-${size == 1 ? 'normal' : 'largest'}${dark ? '-dark' : ''}';
          testWidgets('frame $name', (tester) async {
            now = opened.add(Duration(minutes: minute));
            await pump(tester, screen, me(pin), locale: locale, textScale: size, dark: dark, returned: state == 'again');
            expect(find.byKey(notice), findsOneWidget);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '2248-$name.png');
          });
        }
      }
    }
  }
}

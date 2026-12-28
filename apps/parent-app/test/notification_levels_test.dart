import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/settings/notification_levels_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/notification_levels_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_app.dart';

/// Settings > Notifications (Karim, 3 Dec 2026): one row per alert category, a switch for on/off and a
/// Lock screen / Silent choice when on; SOS and protection alerts locked; the Android background wake obeys
/// the same choice. Each test names the mutant it catches.

class FakeLevelsApi implements NotificationLevelsApi {
  FakeLevelsApi({
    Map<String, NotificationLevel>? initial,
    this.failSave = false,
    this.familyPushMuted = false,
    this.receivesAlerts = true,
  }) : levels = {...?initial};
  final Map<String, NotificationLevel> levels;
  bool failSave;
  final bool familyPushMuted;
  final bool receivesAlerts;
  final List<(String, NotificationLevel)> saves = [];

  @override
  Future<NotificationLevelsSnapshot> fetch() async => (
        categories: kNotificationCategories,
        levels: {...levels},
        familyPushMuted: familyPushMuted,
        receivesAlerts: receivesAlerts,
      );

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    saves.add((category, level));
    if (failSave) throw StateError('offline');
    levels[category] = level;
    return {...levels};
  }
}

class GatedLevelsApi extends FakeLevelsApi {
  final started = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<NotificationLevelsSnapshot> fetch() async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    return super.fetch();
  }
}

Alert alertOf(String id, String category, {String createdAt = '2026-12-03T10:00:00.000Z'}) => Alert.fromJson({
      'id': id,
      'severity': 'warning',
      'category': category,
      'title': 't',
      'body': 'b',
      'metadata': const <String, dynamic>{},
      'createdAt': createdAt,
      'acknowledged': false,
    });

class RecordingNotifier implements LocalNotifier {
  final List<VisibleAlert> shown = [];
  @override
  Future<void> show(VisibleAlert alert) async => shown.add(alert);
  @override
  Future<void> dismiss(VisibleAlert alert) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<FakeLevelsApi> pump(WidgetTester tester,
      {Map<String, NotificationLevel>? initial,
      bool failSave = false,
      bool familyPushMuted = false,
      bool receivesAlerts = true,
      Locale locale = const Locale('en')}) async {
    final api = FakeLevelsApi(
        initial: initial, failSave: failSave, familyPushMuted: familyPushMuted, receivesAlerts: receivesAlerts);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        notificationLevelsApiProvider.overrideWithValue(api),
        notificationLevelsCacheWriterProvider.overrideWithValue((_) async {}),
      ],
      child: localizedTestApp(const NotificationLevelsScreen(), locale: locale),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  testWidgets('every category has a row; SOS and protection are locked with no switch', (tester) async {
    await pump(tester);
    expect(find.text('Notifications'), findsOneWidget);
    for (final category in kNotificationCategories) {
      final row = find.byKey(ValueKey('notifyLevelsRow-$category'));
      await scrollTo(tester, row);
      expect(row, findsOneWidget, reason: '$category must have a row');
      // Mutant: forgetting the locked check would draw a switch that can silence an SOS.
      final hasSwitch = find.byKey(ValueKey('notifyLevelsSwitch-$category'));
      expect(hasSwitch, kLockedNotificationCategories.contains(category) ? findsNothing : findsOneWidget,
          reason: category);
    }
  });

  testWidgets('switching a row off saves "app only" and hides the style choice', (tester) async {
    final api = await pump(tester);
    final sw = find.byKey(const ValueKey('notifyLevelsSwitch-geofence'));
    await scrollTo(tester, sw);
    expect(find.byKey(const ValueKey('notifyLevelsStyle-geofence')), findsOneWidget);
    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(api.saves, [('geofence', NotificationLevel.appOnly)]);
    expect(find.byKey(const ValueKey('notifyLevelsStyle-geofence')), findsNothing);
    expect(find.text('No notification. Shown in Alerts only'), findsOneWidget);
  });

  testWidgets('choosing Silent saves "quiet" in one tap', (tester) async {
    final api = await pump(tester);
    final style = find.byKey(const ValueKey('notifyLevelsStyle-app_blocked'));
    await scrollTo(tester, style);
    await tester.tap(find.descendant(of: style, matching: find.text('Silent')));
    await tester.pumpAndSettle();
    expect(api.saves, [('app_blocked', NotificationLevel.quiet)]);
  });

  testWidgets('turning off a high-risk category asks first, and Cancel keeps it on', (tester) async {
    final api = await pump(tester);
    final sw = find.byKey(const ValueKey('notifyLevelsSwitch-self_harm'));
    await scrollTo(tester, sw);
    await tester.tap(sw);
    await tester.pumpAndSettle();
    // Mutant: dropping the confirm step turns self-harm off on one accidental tap.
    expect(find.byKey(const ValueKey('notifyLevelsOffDialog-self_harm')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notifyLevelsOffCancel')));
    await tester.pumpAndSettle();
    expect(api.saves, isEmpty);
    expect(tester.widget<Switch>(sw).value, isTrue);

    await tester.tap(sw);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notifyLevelsOffConfirm')));
    await tester.pumpAndSettle();
    expect(api.saves, [('self_harm', NotificationLevel.appOnly)]);
  });

  testWidgets('making a high-risk category silent also asks first', (tester) async {
    final api = await pump(tester);
    final style = find.byKey(const ValueKey('notifyLevelsStyle-grooming'));
    await scrollTo(tester, style);
    await tester.tap(find.descendant(of: style, matching: find.text('Silent')));
    await tester.pumpAndSettle();
    // Mutant: routing Silent straight to save would silence grooming alerts on one tap.
    expect(find.byKey(const ValueKey('notifyLevelsQuietDialog-grooming')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notifyLevelsOffCancel')));
    await tester.pumpAndSettle();
    expect(api.saves, isEmpty);
  });

  testWidgets('says so when the family mute or a guardian role means nothing will arrive', (tester) async {
    await pump(tester, familyPushMuted: true);
    expect(find.byKey(const ValueKey('notifyLevelsFamilyMuted')), findsOneWidget);
    await pump(tester, receivesAlerts: false);
    expect(find.byKey(const ValueKey('notifyLevelsNoAlertAccess')), findsOneWidget);
    expect(find.byKey(const ValueKey('notifyLevelsFamilyMuted')), findsNothing);
  });

  for (final lang in ['en', 'ar']) {
    testWidgets('no overflow at 320 x 568 with 200% text ($lang)', (tester) async {
      tester.view.physicalSize = const Size(640, 1136);
      tester.view.devicePixelRatio = 2;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = FakeLevelsApi(initial: {'app_blocked': NotificationLevel.quiet});
      await tester.pumpWidget(ProviderScope(
        overrides: [
          notificationLevelsApiProvider.overrideWithValue(api),
          notificationLevelsCacheWriterProvider.overrideWithValue((_) async {}),
        ],
        child: localizedTestApp(const NotificationLevelsScreen(), locale: Locale(lang)),
      ));
      await tester.pumpAndSettle();
      final ctx = tester.element(find.byKey(const ValueKey('notifyLevelsList')));
      expect(MediaQuery.sizeOf(ctx).width, 320);
      expect(MediaQuery.textScalerOf(ctx).scale(10), 20);
      // UI/UX Bureau: at 200 % the Sound / Silent control has no icons, so its labels never break mid-word.
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('notifyLevelsStyle-self_harm')),
              matching: find.byIcon(Icons.notifications_active_outlined)),
          findsNothing);
      // Scroll the whole list: an overflow anywhere throws a FlutterError the test fails on.
      for (final category in kNotificationCategories) {
        await scrollTo(tester, find.byKey(ValueKey('notifyLevelsRow-$category')));
        expect(tester.takeException(), isNull, reason: '$lang $category');
      }
    });
  }

  for (final lang in ['en', 'ar', 'tr', 'ms']) {
    testWidgets('the whole question can be read at 320 x 568 with 200% text ($lang)', (tester) async {
      tester.view.physicalSize = const Size(640, 1136);
      tester.view.devicePixelRatio = 2;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(tester, locale: Locale(lang));
      final sw = find.byKey(const ValueKey('notifyLevelsSwitch-self_harm'));
      await scrollTo(tester, sw);
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('notifyLevelsOffDialog-self_harm'));
      expect(dialog, findsOneWidget);
      // Mutant: without `scrollable: true` the text is cut off and nothing in the dialog scrolls.
      final view = find.descendant(of: dialog, matching: find.byType(SingleChildScrollView));
      expect(view, findsOneWidget);
      final l10n = tester.element(dialog).l10n;
      final body = find.descendant(of: dialog, matching: find.text(l10n.notifyLevelsOffConfirmBody));
      await tester.drag(view, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(tester.getRect(body).bottom, lessThanOrEqualTo(tester.getRect(view).bottom + 0.5));
      expect(find.byKey(const ValueKey('notifyLevelsOffConfirm')).hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('notifyLevelsOffCancel')).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a failed save puts the row back and says so', (tester) async {
    await pump(tester, failSave: true);
    final sw = find.byKey(const ValueKey('notifyLevelsSwitch-geofence'));
    await scrollTo(tester, sw);
    await tester.tap(sw);
    await tester.pumpAndSettle();
    // Mutant: keeping the optimistic value would show "off" while the server still pushes.
    expect(tester.widget<Switch>(sw).value, isTrue);
    expect(find.textContaining("Couldn't save"), findsOneWidget);
  });

  testWidgets('Arabic renders right to left with the approved category names', (tester) async {
    await pump(tester, locale: const Locale('ar'));
    expect(find.text('الإشعارات'), findsOneWidget);
    final context = tester.element(find.byKey(const ValueKey('notifyLevelsList')));
    expect(Directionality.of(context), TextDirection.rtl);
    expect(find.text('استغاثة'), findsOneWidget);
  });

  group('save ordering (Codex review on #1512)', () {
    test('two overlapping saves whose answers come back in reverse order keep both rows', () async {
      final gates = <Completer<void>>[];
      final server = <String, NotificationLevel>{};
      final api = _GatedApi(server, gates);
      Map<String, NotificationLevel>? cached;
      final notifier = NotificationLevelsNotifier(api: api, writeCache: (l) async => cached = {...l});
      await notifier.load();

      final first = notifier.setLevel('geofence', NotificationLevel.appOnly);
      final second = notifier.setLevel('app_blocked', NotificationLevel.quiet);
      await Future<void>.delayed(Duration.zero);
      // Release the newer answer first, then the older one: the order Codex reproduced.
      expect(gates.length, 1, reason: 'the second save must wait for the first');
      gates[0].complete();
      expect(await first, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(gates.length, 2);
      gates[1].complete();
      expect(await second, isTrue);

      // Mutant: running saves concurrently and applying each whole answer resets geofence to alert.
      expect(notifier.state.levelOf('geofence'), NotificationLevel.appOnly);
      expect(notifier.state.levelOf('app_blocked'), NotificationLevel.quiet);
      expect(cached?['geofence'], NotificationLevel.appOnly);
      expect(cached?['app_blocked'], NotificationLevel.quiet);
    });

    test('while a save is in flight, a later tap on another row is not reset by the earlier answer', () async {
      final gates = <Completer<void>>[];
      final api = _GatedApi(<String, NotificationLevel>{}, gates);
      final notifier = NotificationLevelsNotifier(api: api, writeCache: (_) async {});
      await notifier.load();
      final first = notifier.setLevel('geofence', NotificationLevel.appOnly);
      unawaited(notifier.setLevel('app_blocked', NotificationLevel.quiet));
      await Future<void>.delayed(Duration.zero);
      gates[0].complete();
      await first;
      // The first answer does not know app_blocked yet; the row keeps the parent's newer choice.
      expect(notifier.state.levelOf('app_blocked'), NotificationLevel.quiet);
    });
  });

  group('rollback (Codex review on #1512)', () {
    test('two rejected taps on one row restore the last confirmed value, in UI and cache', () async {
      final api = _ScriptedApi([false, false]);
      Map<String, NotificationLevel>? cached;
      final notifier = NotificationLevelsNotifier(api: api, writeCache: (l) async => cached = {...l});
      await notifier.load();
      final a = notifier.setLevel('geofence', NotificationLevel.appOnly);
      final b = notifier.setLevel('geofence', NotificationLevel.quiet);
      expect(await a, isFalse);
      expect(await b, isFalse);
      // Mutant: restoring the value on screen at tap time leaves the row at App only.
      expect(notifier.state.levelOf('geofence'), NotificationLevel.alert);
      expect(notificationLevelFor(cached ?? const {}, 'geofence'), NotificationLevel.alert);
    });

    test('an earlier success then a later rejection restores the earlier success', () async {
      final api = _ScriptedApi([true, false]);
      Map<String, NotificationLevel>? cached;
      final notifier = NotificationLevelsNotifier(api: api, writeCache: (l) async => cached = {...l});
      await notifier.load();
      final a = notifier.setLevel('geofence', NotificationLevel.appOnly);
      final b = notifier.setLevel('geofence', NotificationLevel.quiet);
      expect(await a, isTrue);
      expect(await b, isFalse);
      expect(notifier.state.levelOf('geofence'), NotificationLevel.appOnly);
      expect(cached?['geofence'], NotificationLevel.appOnly);
    });
  });

  group('cache', () {
    test('a broken or hostile cache reads as "alert" everywhere, and locked categories ignore it', () {
      expect(decodeNotificationLevels('not json'), isEmpty);
      expect(decodeNotificationLevels('[1,2]'), isEmpty);
      final levels = decodeNotificationLevels('{"sos":"app_only","geofence":"quiet","x":"loud"}');
      expect(notificationLevelFor(levels, 'sos'), NotificationLevel.alert);
      expect(notificationLevelFor(levels, 'geofence'), NotificationLevel.quiet);
      expect(notificationLevelFor(levels, 'x'), NotificationLevel.alert);
      expect(encodeNotificationLevels({'sos': NotificationLevel.appOnly, 'geofence': NotificationLevel.alert}), '{}');
    });

    test('a delayed old cache write is suppressed after the generation changes', () async {
      final controller = SessionScopeController();
      final api = GatedLevelsApi();
      final container = ProviderContainer(overrides: [
        sessionScopeControllerProvider.overrideWithValue(controller),
        notificationLevelsApiProvider.overrideWithValue(api),
      ]);
      addTearDown(container.dispose);
      final subscription = container.listen(notificationLevelsProvider, (_, __) {});
      addTearDown(subscription.close);
      container.read(notificationLevelsProvider.notifier);
      await api.started.future;
      controller.advance();
      api.gate.complete();
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      await container.read(notificationLevelsProvider.notifier).load();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kNotificationLevelsKey), isNull);
    });
  });

  group('background wake obeys the levels', () {
    BackgroundAlertWake wake(RecordingNotifier notifier, Map<String, NotificationLevel> levels, Set<String> store) =>
        BackgroundAlertWake(
          readJwt: () async => 'jwt',
          fetchAlerts: (_) async => AlertFetchOk([
            alertOf('a-geo', 'geofence'),
            alertOf('a-app', 'app_blocked'),
            alertOf('a-sos', 'sos'),
          ]),
          notifier: notifier,
          readShown: (_) async => {...store},
          writeShown: (ids) async => store.addAll(ids),
          toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
          readLevels: (_) async => WakeNotificationLevels(levels),
          claimer: AlertPresentationClaimer(),
        );

    test('app only posts nothing but remembers it; silent posts quietly; SOS stays loud', () async {
      final notifier = RecordingNotifier();
      final store = <String>{};
      final outcome = await wake(
              notifier,
              {
                'geofence': NotificationLevel.appOnly,
                'app_blocked': NotificationLevel.quiet,
                'sos': NotificationLevel.appOnly,
              },
              store)
          .run();
      expect(outcome, WakeOutcome.shown);
      // Mutant: ignoring the level would post a-geo too.
      expect(notifier.shown.map((v) => v.alertId), unorderedEquals(['a-app', 'a-sos']));
      expect(notifier.shown.firstWhere((v) => v.alertId == 'a-app').quiet, isTrue);
      expect(notifier.shown.firstWhere((v) => v.alertId == 'a-sos').quiet, isFalse);
      // Mutant: not remembering a-geo would pop it up on the next wake.
      expect(store, containsAll(['a-geo', 'a-app', 'a-sos']));
    });

    test('a wake that cannot read the levels notifies everything with sound (never silent)', () async {
      final notifier = RecordingNotifier();
      final store = <String>{};
      final w = BackgroundAlertWake(
        readJwt: () async => 'jwt',
        fetchAlerts: (_) async => AlertFetchOk([alertOf('a-geo', 'geofence')]),
        notifier: notifier,
        readShown: (_) async => {...store},
        writeShown: (ids) async => store.addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: (_) async => throw StateError('offline'),
        claimer: AlertPresentationClaimer(),
      );
      expect(await w.run(), WakeOutcome.shown);
      // Mutant: treating a failed read as "app only" would drop the alert for good.
      expect(notifier.shown.single.alertId, 'a-geo');
      expect(notifier.shown.single.quiet, isFalse);
    });

    test('when every new alert is app only, nothing is posted and all are remembered', () async {
      final notifier = RecordingNotifier();
      final store = <String>{};
      final levels = {
        'geofence': NotificationLevel.appOnly,
        'app_blocked': NotificationLevel.appOnly,
      };
      final w = BackgroundAlertWake(
        readJwt: () async => 'jwt',
        fetchAlerts: (_) async => AlertFetchOk([alertOf('a-geo', 'geofence'), alertOf('a-app', 'app_blocked')]),
        notifier: notifier,
        readShown: (_) async => {...store},
        writeShown: (ids) async => store.addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: (_) async => WakeNotificationLevels(levels),
        claimer: AlertPresentationClaimer(),
      );
      expect(await w.run(), WakeOutcome.nothingNew);
      expect(notifier.shown, isEmpty);
      expect(store, containsAll(['a-geo', 'a-app']));
    });

    test(
        'an alert made while its category was app only stays in the app after the category is turned back on '
        '(Codex #1512)', () async {
      // a-old was created at 10:00 while geofence was "in the app only" (no wake was sent). The parent turned
      // geofence back to Sound at 10:05. At 10:10 an unrelated alert wakes the phone; the catch-up sees both.
      final notifier = RecordingNotifier();
      final store = <String>{};
      final w = BackgroundAlertWake(
        readJwt: () async => 'jwt',
        fetchAlerts: (_) async => AlertFetchOk([
          alertOf('old-while-off', 'geofence', createdAt: '2026-12-06T10:00:00.000Z'),
          alertOf('new-geo', 'geofence', createdAt: '2026-12-06T10:08:00.000Z'),
          alertOf('new-wake', 'app_blocked', createdAt: '2026-12-06T10:10:00.000Z'),
        ]),
        notifier: notifier,
        readShown: (_) async => {...store},
        writeShown: (ids) async => store.addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: (_) async => WakeNotificationLevels(
          const {},
          onSince: {'geofence': DateTime.parse('2026-12-06T10:05:00.000Z')},
        ),
        claimer: AlertPresentationClaimer(),
      );
      expect(await w.run(), WakeOutcome.shown);
      // Mutant: reading only today's level would also post old-while-off.
      expect(notifier.shown.map((v) => v.alertId), unorderedEquals(['new-geo', 'new-wake']));
      // Remembered, so it never pops up on a later wake; it is still in the Alerts list (the server keeps it).
      expect(store, containsAll(['old-while-off', 'new-geo', 'new-wake']));
      final again = RecordingNotifier();
      final w2 = BackgroundAlertWake(
        readJwt: () async => 'jwt',
        fetchAlerts: (_) async =>
            AlertFetchOk([alertOf('old-while-off', 'geofence', createdAt: '2026-12-06T10:00:00.000Z')]),
        notifier: again,
        readShown: (_) async => {...store},
        writeShown: (ids) async => store.addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: (_) async => WakeNotificationLevels.none,
        claimer: AlertPresentationClaimer(),
      );
      expect(await w2.run(), WakeOutcome.nothingNew);
      expect(again.shown, isEmpty);
    });

    test('an on-since stamp on SOS or tamper never suppresses them (Codex #1512)', () async {
      final notifier = RecordingNotifier();
      final store = <String>{};
      final w = BackgroundAlertWake(
        readJwt: () async => 'jwt',
        fetchAlerts: (_) async => AlertFetchOk([
          alertOf('old-sos', 'sos', createdAt: '2026-12-06T10:00:00.000Z'),
          alertOf('old-tamper', 'tamper', createdAt: '2026-12-06T10:00:00.000Z'),
        ]),
        notifier: notifier,
        readShown: (_) async => {...store},
        writeShown: (ids) async => store.addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: (_) async => WakeNotificationLevels(
          const {},
          onSince: {
            'sos': DateTime.parse('2026-12-06T10:05:00.000Z'),
            'tamper': DateTime.parse('2026-12-06T10:05:00.000Z'),
          },
        ),
        claimer: AlertPresentationClaimer(),
      );
      expect(await w.run(), WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), unorderedEquals(['old-sos', 'old-tamper']));
      expect(notifier.shown.every((v) => !v.quiet), isTrue);
    });

    test('the wake parses the on-since map from the server answer', () {
      final parsed = parseWakeNotificationLevels({
        'levels': {'geofence': 'quiet'},
        'onSince': {'geofence': '2026-12-06T10:05:00.000Z', 'web_threat': 'not a time', 'x': 3},
      });
      expect(parsed.levels['geofence'], NotificationLevel.quiet);
      expect(parsed.onSince.keys, ['geofence']);
      expect(parsed.decidedInAppOnly('geofence', DateTime.parse('2026-12-06T10:00:00Z')), isTrue);
      expect(parsed.decidedInAppOnly('geofence', DateTime.parse('2026-12-06T10:06:00Z')), isFalse);
      // Unknown creation time: notify (never silent by guess).
      expect(parsed.decidedInAppOnly('geofence', null), isFalse);
    });
  });

  group('#1646 fallback category parity', () {
    // Mutant: dropping `update_declined`, `helpline_visit`, or `suggestive_site` from
    // `kNotificationCategories` leaves the offline fallback missing that row and causes
    // `notificationLevelsCustomProvider` to ignore a muted preference for it.
    test('kNotificationCategories covers every settable serverAlertCategory and every entry has a dedicated icon', () {
      for (final category in serverAlertCategories.where((c) => c != 'ring')) {
        expect(
          kNotificationCategories,
          contains(category),
          reason: 'offline fallback kNotificationCategories is missing settable server alert category "$category"',
        );
      }
      expect(kNotificationCategories, containsAll(<String>['helpline_visit', 'suggestive_site', 'update_declined']));
      expect(kNotificationCategories, hasLength(21));
      for (final category in kNotificationCategories) {
        expect(
          NotificationLevelsScreen.iconFor(category),
          isNot(Icons.notifications_outlined),
          reason: 'category "$category" must have a dedicated icon rather than the generic bell fallback',
        );
      }
    });

    // Mutant: removing `update_declined` from `kNotificationCategories` makes
    // `notificationLevelsCustomProvider` report "All on" (false) when only `update_declined` is silenced.
    test('notificationLevelsCustomProvider detects muted update_declined in cached preferences', () async {
      SharedPreferences.setMockInitialValues({
        kNotificationLevelsKey: '{"update_declined":"quiet"}',
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(await container.read(notificationLevelsCustomProvider.future), isTrue);
    });

    // Codex review (#1883#7693964061): live `GET /v1/me/notification-levels` omits `suggestive_site`
    // (20 rows) when server-side suggestive-site alerts are off and rejects `PUT` for it with HTTP 400.
    // Explicit server lists (20 or 21 rows) stay authoritative; missing/empty `categories` must fall back
    // conservatively (omitting `suggestive_site`) so the UI never displays a control the server rejects.
    Future<void> pumpParsedResponse(WidgetTester tester, Map<String, Object?> payload) async {
      final parsed = parseNotificationLevels(payload);
      final api = _SnapshotApi(parsed);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          notificationLevelsApiProvider.overrideWithValue(api),
          notificationLevelsCacheWriterProvider.overrideWithValue((_) async {}),
        ],
        child: localizedTestApp(const NotificationLevelsScreen()),
      ));
      await tester.pumpAndSettle();
    }

    // Mutant: filtering out `suggestive_site` unconditionally would hide it even when the server explicitly sends all 21.
    testWidgets('explicit 21-category server response shows suggestive_site and update_declined', (tester) async {
      await pumpParsedResponse(tester, {
        'categories': kNotificationCategories,
        'levels': {'update_declined': 'alert', 'suggestive_site': 'alert'},
      });
      final suggestiveRow = find.byKey(const ValueKey('notifyLevelsRow-suggestive_site'));
      await scrollTo(tester, suggestiveRow);
      expect(suggestiveRow, findsOneWidget);
      final updateDeclinedRow = find.byKey(const ValueKey('notifyLevelsRow-update_declined'));
      await scrollTo(tester, updateDeclinedRow);
      expect(updateDeclinedRow, findsOneWidget);
    });

    // Mutant: ignoring the explicit 20-row server list would still render suggestive_site.
    testWidgets('explicit 20-category server response omits suggestive_site while showing update_declined', (tester) async {
      final withoutSuggestive = kNotificationCategories.where((c) => c != 'suggestive_site').toList(growable: false);
      expect(withoutSuggestive, hasLength(20));
      await pumpParsedResponse(tester, {
        'categories': withoutSuggestive,
        'levels': {'update_declined': 'alert'},
      });
      final updateDeclinedRow = find.byKey(const ValueKey('notifyLevelsRow-update_declined'));
      await scrollTo(tester, updateDeclinedRow);
      expect(updateDeclinedRow, findsOneWidget);
      expect(find.byKey(const ValueKey('notifyLevelsRow-suggestive_site')), findsNothing);
    });

    // Mutant: falling back to the full 21-item `kNotificationCategories` when `categories` is missing
    // renders `suggestive_site`, which the server rejects with HTTP 400 when suggestive-site alerts are off.
    testWidgets('missing categories in server response uses conservative 20-row fallback omitting suggestive_site',
        (tester) async {
      final parsed = parseNotificationLevels({'levels': {'update_declined': 'quiet'}});
      expect(parsed.categories, hasLength(20));
      expect(parsed.categories, isNot(contains('suggestive_site')));
      expect(parsed.categories, containsAll(<String>['helpline_visit', 'update_declined']));

      await pumpParsedResponse(tester, {'levels': {'update_declined': 'quiet'}});
      final updateDeclinedRow = find.byKey(const ValueKey('notifyLevelsRow-update_declined'));
      await scrollTo(tester, updateDeclinedRow);
      expect(updateDeclinedRow, findsOneWidget);
      expect(find.byKey(const ValueKey('notifyLevelsRow-suggestive_site')), findsNothing);
    });

    // Mutant: falling back to the full 21-item `kNotificationCategories` when `categories` is empty
    // renders `suggestive_site`, which the server rejects with HTTP 400 when suggestive-site alerts are off.
    testWidgets('empty categories list in server response uses conservative 20-row fallback omitting suggestive_site',
        (tester) async {
      final parsed = parseNotificationLevels({'categories': const <String>[], 'levels': {'update_declined': 'alert'}});
      expect(parsed.categories, hasLength(20));
      expect(parsed.categories, isNot(contains('suggestive_site')));
      expect(parsed.categories, containsAll(<String>['helpline_visit', 'update_declined']));

      await pumpParsedResponse(tester, {'categories': const <String>[], 'levels': {'update_declined': 'alert'}});
      final updateDeclinedRow = find.byKey(const ValueKey('notifyLevelsRow-update_declined'));
      await scrollTo(tester, updateDeclinedRow);
      expect(updateDeclinedRow, findsOneWidget);
      expect(find.byKey(const ValueKey('notifyLevelsRow-suggestive_site')), findsNothing);
    });
  });
}

class _SnapshotApi implements NotificationLevelsApi {
  _SnapshotApi(this.snapshot);
  final NotificationLevelsSnapshot snapshot;

  @override
  Future<NotificationLevelsSnapshot> fetch() async => snapshot;

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async => {
        ...snapshot.levels,
        category: level,
      };
}

/// Each save waits on its own gate before answering with the server's whole map, so a test decides when
/// every answer arrives.
class _GatedApi implements NotificationLevelsApi {
  _GatedApi(this.server, this.gates);
  final Map<String, NotificationLevel> server;
  final List<Completer<void>> gates;

  @override
  Future<NotificationLevelsSnapshot> fetch() async =>
      (categories: kNotificationCategories, levels: {...server}, familyPushMuted: false, receivesAlerts: true);

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    final gate = Completer<void>();
    gates.add(gate);
    server[category] = level;
    final snapshot = {...server};
    await gate.future;
    return snapshot;
  }
}

/// Answers each save with success or rejection in the scripted order; a success updates the server map.
class _ScriptedApi implements NotificationLevelsApi {
  _ScriptedApi(this.script);
  final List<bool> script;
  final Map<String, NotificationLevel> server = {};
  int _i = 0;

  @override
  Future<NotificationLevelsSnapshot> fetch() async =>
      (categories: kNotificationCategories, levels: {...server}, familyPushMuted: false, receivesAlerts: true);

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    await Future<void>.delayed(Duration.zero);
    if (!script[_i++]) throw StateError('rejected');
    server[category] = level;
    return {...server};
  }
}

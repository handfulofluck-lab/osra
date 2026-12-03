import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/settings/notification_levels_screen.dart';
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
  FakeLevelsApi({Map<String, NotificationLevel>? initial, this.failSave = false}) : levels = {...?initial};
  final Map<String, NotificationLevel> levels;
  bool failSave;
  final List<(String, NotificationLevel)> saves = [];

  @override
  Future<({List<String> categories, Map<String, NotificationLevel> levels})> fetch() async =>
      (categories: kNotificationCategories, levels: {...levels});

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    saves.add((category, level));
    if (failSave) throw StateError('offline');
    levels[category] = level;
    return {...levels};
  }
}

Alert alertOf(String id, String category) => Alert.fromJson({
      'id': id,
      'severity': 'warning',
      'category': category,
      'title': 't',
      'body': 'b',
      'metadata': const <String, dynamic>{},
      'createdAt': '2026-12-03T10:00:00.000Z',
      'acknowledged': false,
    });

class RecordingNotifier implements LocalNotifier {
  final List<VisibleAlert> shown = [];
  @override
  Future<void> show(VisibleAlert alert) async => shown.add(alert);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<FakeLevelsApi> pump(WidgetTester tester,
      {Map<String, NotificationLevel>? initial, bool failSave = false, Locale locale = const Locale('en')}) async {
    final api = FakeLevelsApi(initial: initial, failSave: failSave);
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
          readShown: () async => {...store},
          writeShown: (ids) async => store
            ..clear()
            ..addAll(ids),
          toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
          readLevels: () async => levels,
          claimer: AlertPresentationClaimer(),
        );

    test('app only posts nothing but remembers it; silent posts quietly; SOS stays loud', () async {
      final notifier = RecordingNotifier();
      final store = <String>{};
      final outcome = await wake(notifier, {
        'geofence': NotificationLevel.appOnly,
        'app_blocked': NotificationLevel.quiet,
        'sos': NotificationLevel.appOnly,
      }, store)
          .run();
      expect(outcome, WakeOutcome.shown);
      // Mutant: ignoring the level would post a-geo too.
      expect(notifier.shown.map((v) => v.alertId), unorderedEquals(['a-app', 'a-sos']));
      expect(notifier.shown.firstWhere((v) => v.alertId == 'a-app').quiet, isTrue);
      expect(notifier.shown.firstWhere((v) => v.alertId == 'a-sos').quiet, isFalse);
      // Mutant: not remembering a-geo would pop it up on the next wake.
      expect(store, containsAll(['a-geo', 'a-app', 'a-sos']));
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
        readShown: () async => {...store},
        writeShown: (ids) async => store
          ..clear()
          ..addAll(ids),
        toVisible: (a) => VisibleAlert(alertId: a.id, title: a.title, body: a.body),
        readLevels: () async => levels,
        claimer: AlertPresentationClaimer(),
      );
      expect(await w.run(), WakeOutcome.nothingNew);
      expect(notifier.shown, isEmpty);
      expect(store, containsAll(['a-geo', 'a-app']));
    });
  });
}

import 'dart:convert';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _t0 = DateTime.utc(2026, 12, 24, 9);

Alert _alert(
  String id, {
  int minutesAgo = 0,
  DateTime? at,
  DateTime? createdAt,
  int attempts = 1,
  bool acknowledged = false,
  String category = 'tamper',
}) {
  final activity = at ?? _t0.subtract(Duration(minutes: minutesAgo));
  return Alert(
    id: id,
    childId: 'c1',
    severity: 'warning',
    category: category,
    title: id,
    body: id,
    createdAt: createdAt ?? activity,
    lastActivityAt: activity,
    attemptCount: attempts,
    acknowledged: acknowledged,
  );
}

List<Alert> _list(int count, {String prefix = 'a'}) => [
      for (var i = 0; i < count; i++)
        _alert('$prefix-${(999 - i).toString()}', minutesAgo: i),
    ];

int _bell(AlertsSeenState seen, int total, List<Alert> items) =>
    computeUnseenAlertCount(
      UnacknowledgedAlertsSummary(total: total, items: items),
      seen,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('#1972 a feed visit and an unread list that cross each other', () {
    test('the unread list arrives after the visit: everything old is seen', () async {
      final all = _list(110);
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(all.take(20), feedTotal: 110);

      // Mutant: dropping the floor test in isUnseen counts rows 21-50 as new (30).
      expect(_bell(seen.state, 110, all.take(50).toList()), 0);

      // Mutant: without reconcileBaseline the baseline stays at the 20 rows of the page, and
      // 60 later alerts show 150 instead of 60.
      expect(seen.state.seenUnackedBaseline, 20);
      await seen.reconcileBaseline(
        UnacknowledgedAlertsSummary(total: 110, items: all.take(50).toList()),
      );
      expect(seen.state.seenUnackedBaseline, 110);
      final sixtyNew = [
        for (var i = 0; i < 60; i++)
          _alert('n-$i', at: _t0.add(Duration(minutes: 60 - i))),
      ];
      expect(_bell(seen.state, 170, sixtyNew.take(50).toList()), 60);
    });

    test('an alert only in the unread list was never shown and stays on the bell', () async {
      final page = _list(20);
      final arrived = _alert('z-new', at: _t0.add(const Duration(seconds: 5)));
      final seen = AlertsSeenNotifier();
      // Mutant: marking every snapshot row seen returns 0.
      await seen.markFeedViewed(
        page,
        feedTotal: 20,
        unackedTotalSnapshot: 21,
        unackedItemsSnapshot: [arrived, ...page],
      );
      expect(_bell(seen.state, 21, [arrived, ...page]), 1);

      // The same with a later page behind the first one.
      final all = _list(60);
      final paged = AlertsSeenNotifier();
      await paged.markFeedViewed(
        all.take(20),
        feedTotal: 60,
        unackedTotalSnapshot: 61,
        unackedItemsSnapshot: [arrived, ...all.take(49)],
      );
      expect(_bell(paged.state, 61, [arrived, ...all.take(49)]), 1);
    });

    test('the floor uses the list order, ties included', () async {
      final page = [
        for (var i = 0; i < 19; i++) _alert('m-$i', at: _t0.add(Duration(minutes: 20 - i))),
        _alert('m-floor', at: _t0),
      ];
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(page, feedTotal: 40);
      // Same time, lower id: it was row 21. Same time, higher id: it would have been on the page.
      // Mutant: comparing the time alone gives the same answer for both.
      expect(seen.state.isUnseen(_alert('a-below', at: _t0)), isFalse);
      expect(seen.state.isUnseen(_alert('z-above', at: _t0)), isTrue);
    });

    test('a new alert that carries an older time is still new', () async {
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(_list(20), feedTotal: 40);
      // A phone that was offline reports yesterday's incident after the visit.
      // Mutant: ignoring createdAt hides it.
      final late = _alert(
        'late',
        at: _t0.subtract(const Duration(days: 1)),
        createdAt: _t0.add(const Duration(minutes: 1)),
      );
      expect(seen.state.isUnseen(late), isTrue);
    });

    test('an unread list that was on its way does not ring for a reviewed alert', () async {
      final page = _list(3);
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(page, feedTotal: 3, unackedTotalSnapshot: 3, unackedItemsSnapshot: page);
      await seen.markAcknowledged(page.first.id, reviewed: page.first);
      // Mutant: forgetting the activity time on review returns 1.
      expect(_bell(seen.state, 3, page), 0);
      expect(seen.state.seenUnackedBaseline, 2);
    });

    test('reviewing an alert that arrived after the visit keeps the baseline', () async {
      final page = _list(3);
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(page, feedTotal: 3, unackedTotalSnapshot: 3, unackedItemsSnapshot: page);
      final arrived = _alert('new', at: _t0.add(const Duration(minutes: 1)));
      await seen.markAcknowledged('new', reviewed: arrived);
      expect(seen.state.seenUnackedBaseline, 3);
    });

    test('a late review of an older count leaves the newer count seen', () async {
      final two = _alert('g', attempts: 2, category: 'social_concern');
      final three = _alert('g',
          attempts: 3, category: 'social_concern', at: _t0.add(const Duration(minutes: 1)));
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed([three], feedTotal: 1, unackedTotalSnapshot: 1, unackedItemsSnapshot: [three]);
      await seen.markAcknowledged('g', reviewed: two);
      expect(seen.state.seenVersions['g'], 3);
      expect(_bell(seen.state, 1, [three]), 0);
    });

    test('an old alert that moved up is counted once when more than one page is new', () async {
      final old = _list(50);
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed(old.take(20), feedTotal: 50, unackedTotalSnapshot: 50, unackedItemsSnapshot: old);
      final bumped = _alert(old.first.id, at: _t0.add(const Duration(hours: 2)), attempts: 2);
      final fresh = [
        for (var i = 0; i < 59; i++) _alert('n-$i', at: _t0.add(Duration(minutes: 60 - i))),
      ];
      // 59 new and 1 bumped. 60 unseen in all, 109 unread. Mutant: subtracting the whole baseline gives 59.
      expect(_bell(seen.state, 109, [bumped, ...fresh.take(49)]), 60);
    });
  });

  group('#1973 raised again with the same count', () {
    test('rings once, a copy of the same incident does not', () async {
      final first = _alert('setup');
      final again = _alert('setup', at: _t0.add(const Duration(hours: 1)), createdAt: _t0);
      final seen = AlertsSeenNotifier();
      await seen.markFeedViewed([first], feedTotal: 1, unackedTotalSnapshot: 1, unackedItemsSnapshot: [first]);
      expect(_bell(seen.state, 1, [first]), 0);
      // Mutant: comparing attempts alone returns 0.
      expect(_bell(seen.state, 1, [again]), 1);
      await seen.markFeedViewed([again], feedTotal: 1, unackedTotalSnapshot: 1, unackedItemsSnapshot: [again]);
      expect(_bell(seen.state, 1, [again]), 0);
      // An older answer that arrives late is not a new incident.
      expect(_bell(seen.state, 1, [first]), 0);
    });

    test('comes back after "mark as read" and "dismiss"', () async {
      final first = _alert('setup');
      final again = _alert('setup', at: _t0.add(const Duration(hours: 1)));
      final bulk = AlertsBulkNotifier();
      await bulk.markRead([first]);
      await bulk.dismiss([first]);
      expect(bulk.state.isCleared(first), isTrue);
      // Mutant: marks by attempt count alone keep it hidden for ever.
      expect(bulk.state.isRead(again), isFalse);
      expect(bulk.state.visibleAlerts([again]), [again]);
      final restored = AlertsBulkState.fromJson(
          Map<String, dynamic>.from(jsonDecode(jsonEncode(bulk.state.toJson())) as Map));
      expect(restored.isDismissed(first), isTrue);
      expect(restored.isDismissed(again), isFalse);
      await bulk.restoreDismissed(['setup']);
      await bulk.restoreRead(['setup']);
      expect(bulk.state.toJson(), isEmpty);
    });
  });

  test('the state survives a restart, and the state of an older version still works', () async {
    final all = _list(110);
    final seen = AlertsSeenNotifier();
    await seen.markFeedViewed(all.take(20), feedTotal: 110);
    final reloaded = AlertsSeenNotifier();
    await reloaded.load();
    expect(reloaded.state.toJson(), seen.state.toJson());
    expect(_bell(reloaded.state, 110, all.take(50).toList()), 0);

    final old = AlertsSeenState.fromJson({'v': true, 'b': 1, 's': {'a-999': 1}});
    expect(_bell(old, 1, [all.first]), 0);
    expect(_bell(old, 2, [_alert('new', at: _t0.add(const Duration(minutes: 1))), all.first]), 1);
  });

  test('alerts with the same time keep the server order (highest id first)', () {
    final a = _alert('a'), b = _alert('b'), c = _alert('c');
    // Mutant: sorting by time alone keeps the arrival order.
    expect([for (final x in mergeAlertsInPlace([a], [c, b])) x.id], ['c', 'b', 'a']);
  });
}

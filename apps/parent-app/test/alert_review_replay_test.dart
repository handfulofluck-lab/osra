import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

Map<String, dynamic> _row(
  String type,
  int n,
  bool reviewed, {
  String? message,
}) => {
  'id': 'group',
  'childId': 'child-1',
  'category': type,
  'severity': 'warning',
  'title': 'synthetic',
  'body': message ?? '',
  'acknowledged': reviewed,
  'attemptCount': n,
  'metadata': {'flaggedCount': n, 'latestSourceEventId': 'source-$n'},
  'createdAt': '2026-12-12T08:00:00Z',
  'lastActivityAt': DateTime.utc(2026, 12, 12, 8, n).toIso8601String(),
};

void _expectRow(WidgetTester t, bool p14, int n, bool ack) {
  if (p14) {
    expect(find.byKey(const ValueKey('p14-row-group')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('p14-unread-dot-group')),
      ack ? findsNothing : findsOneWidget,
    );
  } else {
    final item = t.widget<AlertTile>(find.byType(AlertTile)).alert;
    expect(item.attemptCount, n);
    expect(item.acknowledged, ack);
  }
  expect(t.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  for (final category in ['social_concern', 'gaming_chat']) {
    for (final p14 in [true, false]) {
      // A periodic read uses 20 rows and the provider refresh uses 50.
      // Hold one while the other returns, then reverse the two sources.
      for (final growth in [true, false]) {
        for (final oldLimit in [20, 50]) {
          testWidgets(
            'delayed $oldLimit after updated review growth=$growth, P14=$p14, $category',
            (t) async {
              final pending = Completer<Object?>();
              final old = _row(category, 2, growth);
              final fresh = _row(category, growth ? 3 : 2, !growth);
              bool racing = false;
              bool delayed = false;
              bool released = false;
              final reads = <int>[];
              final api = FakeApiClient({
                ...standardRoutes(),
                'GET /v1/alerts': (r) {
                  final limit = r.query['limit'] as int;
                  final data = {
                    'items': [racing && limit != oldLimit ? fresh : old],
                    'total': 1,
                    'limit': limit,
                    'page': 1,
                  };
                  if (racing && r.query['ack'] == null) {
                    reads.add(limit);
                    if (limit == oldLimit) {
                      delayed = true;
                      return FakeDeferred(
                        pending.future.then((v) {
                          released = true;
                          return v;
                        }),
                      );
                    }
                  }
                  return data;
                },
              });
              await t.pumpWidget(
                ProviderScope(
                  overrides: [apiClientProvider.overrideWithValue(api)],
                  child: localizedTestApp(
                    p14 ? const AlertsP14Screen() : const AlertsScreen(),
                  ),
                ),
              );
              await t.pumpAndSettle();
              final scope = ProviderScope.containerOf(
                t.element(find.byType(p14 ? AlertsP14Screen : AlertsScreen)),
                listen: false,
              );
              _expectRow(t, p14, 2, growth);
              racing = true;
              Future<void> request(int limit) async {
                if (limit == 50) {
                  final current = alertsProvider(const AlertFilter());
                  scope.invalidate(current);
                  await t.pump();
                  await t.pump(const Duration(milliseconds: 200));
                } else {
                  await t.pump(const Duration(seconds: 30));
                }
                await t.pumpAndSettle();
              }

              final freshLimit = oldLimit == 20 ? 50 : 20;
              await request(oldLimit);
              expect(delayed, isTrue);
              await request(freshLimit);
              expect(reads, [oldLimit, freshLimit]);
              expect(released, isFalse);
              _expectRow(t, p14, growth ? 3 : 2, !growth);
              pending.complete({
                'items': [old],
                'total': 1,
                'limit': oldLimit,
                'page': 1,
              });
              await t.pumpAndSettle();
              expect(released, isTrue);
              // The two reads really crossed. A stale open response must not undo
              // the confirmed review, nor can an old review clear a larger count.
              _expectRow(t, p14, growth ? 3 : 2, !growth);
              expect(api.calls('POST', '/v1/alerts/group/ack'), isEmpty);
            },
          );
        }
      }
      for (final current in [1, 3]) {
        testWidgets(
          '$category feed P14=$p14 same-count replay after confirmed review at $current then genuine growth',
          (t) async {
            var snapshot = _row(category, current, true);
            final api = FakeApiClient({
              ...standardRoutes(),
              'GET /v1/alerts': (r) {
                final hidden =
                    r.query['ack'] == 'false' &&
                    snapshot['acknowledged'] == true;
                return {
                  'items': [if (!hidden) snapshot],
                  'total': hidden ? 0 : 1,
                  'page': 1,
                  'limit': 20,
                };
              },
            });
            await t.pumpWidget(
              ProviderScope(
                overrides: [apiClientProvider.overrideWithValue(api)],
                child: localizedTestApp(
                  p14 ? const AlertsP14Screen() : const AlertsScreen(),
                ),
              ),
            );
            await t.pumpAndSettle();
            Future<void> poll(int n, bool reviewed) async {
              final before = api.calls('GET', '/v1/alerts').length;
              snapshot = _row(category, n, reviewed);
              await t.pump(const Duration(seconds: 30));
              await t.pumpAndSettle();
              expect(
                api.calls('GET', '/v1/alerts').length,
                greaterThan(before),
              );
              expect(api.calls('POST', '/v1/alerts/group/ack'), isEmpty);
            }

            // Last response wins would undo a real review. Pinning the ID
            // forever instead would hide the next message.
            _expectRow(t, p14, current, true);
            await poll(current, false);
            _expectRow(t, p14, current, true);
            await poll(current + 1, false);
            _expectRow(t, p14, current + 1, false);
            await poll(current, true);
            _expectRow(t, p14, current + 1, false);
            await poll(current + 1, true);
            _expectRow(t, p14, current + 1, true);
          },
        );
      }
    }
  }
  // Ignoring the whole incoming snapshot would keep the outdated body.
  test(
    'new presentation fields replace an older reviewed copy at identical count',
    () {
      final past = Alert.fromJson(
        _row('social_concern', 3, true, message: 'old body'),
      );
      final fresh = Alert.fromJson(_row('social_concern', 3, false));
      final actual = mergeAlertsInPlace([past], [fresh]).single;
      expect(actual.body, isEmpty);
      expect(actual.acknowledged, isTrue);
    },
  );
  test('a different alert with the same version stays open', () {
    final past = Alert.fromJson(_row('social_concern', 3, true));
    final fresh = Alert.fromJson({
      ..._row('social_concern', 3, false),
      'id': 'another',
    });
    final result = mergeAlertsInPlace([past], [fresh]);
    expect(result, hasLength(2));
    expect(result.singleWhere((r) => r.id == 'another').acknowledged, isFalse);
  });
  // M7: the equality check alone lets two absent child IDs match.
  // Keep every other version field identical to isolate the nonempty guard.
  for (final category in ['social_concern', 'gaming_chat']) {
    test('two missing child IDs cannot transfer a $category review', () {
      Alert row(bool reviewed) =>
          Alert.fromJson({..._row(category, 3, reviewed), 'childId': ''});
      final result = mergeAlertsInPlace([row(true)], [row(false)]);
      expect(result.single.acknowledged, isFalse);
    });
  }
  test('non-social updates still apply', () {
    final past = Alert.fromJson(_row('tamper', 1, true));
    final fresh = Alert.fromJson(_row('tamper', 1, false));
    expect(mergeAlertsInPlace([past], [fresh]).single.acknowledged, isFalse);
  });

  for (final entry in <String, Map<String, dynamic>>{
    'child': {'childId': 'child-2'},
    'missing child': {'childId': ''},
    'device': {'deviceId': 'd2'},
    'category': {'category': 'gaming_chat'},
    'version': {'attemptCount': 4},
    'display': {
      'metadata': {'flaggedCount': 4, 'latestSourceEventId': 'source-3'},
    },
    'timestamp': {'lastActivityAt': '2026-12-12T08:04:00Z'},
    'source': {
      'metadata': {'flaggedCount': 3, 'latestSourceEventId': 'changed'},
    },
  }.entries) {
    test('do not transfer review across a change in ${entry.key}', () {
      final past = Alert.fromJson(_row('social_concern', 3, true));
      final fresh = Alert.fromJson({
        ..._row('social_concern', 3, false),
        ...entry.value,
      });
      expect(mergeAlertsInPlace([past], [fresh]).single.acknowledged, isFalse);
    });
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1211: P-22's time zone row was read-only until the family snapshot's `timezone` was parsed.
/// These tests pin the write path and the two things a parent must never be misled about: the row
/// after a save, and the old zone after a failure.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Map<String, dynamic> familyWithZone({String? zone, int? offset}) {
    final base = familyMeTwoChildren();
    return {
      ...base,
      'family': {
        ...(base['family'] as Map<String, dynamic>),
        if (zone != null) 'timezone': zone,
        if (zone != null) 'timezoneSource': 'parent',
        if (offset != null) 'utcOffsetMinutes': offset,
      },
    };
  }

  Future<void> pumpSettings(WidgetTester tester, FakeApiClient api) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const SettingsScreen()),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('the row names the family zone, and a pick saves its IANA id', (tester) async {
    var family = familyWithZone(zone: 'Asia/Dubai', offset: 240);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family,
      'PATCH /v1/family/me': (req) {
        final id = req.body['timezone'] as String;
        family = familyWithZone(zone: id, offset: id == 'Asia/Riyadh' ? 180 : 240);
        return {
          'family': {'id': 'fam-1', 'timezone': id, 'timezoneSource': 'parent'},
        };
      },
    });

    await pumpSettings(tester, api);
    expect(find.text('Dubai (GMT+4)'), findsOneWidget);

    final row = find.byKey(const ValueKey('settingsRow-timeZone'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('Choose time zone'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('settingsTimezoneSearch')), 'Riyadh');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Riyadh (GMT+3)'));
    await flushFakeHttp(tester);

    expect(api.calls('PATCH', '/v1/family/me').single.body, {'timezone': 'Asia/Riyadh'});
    // The row reads the refreshed family snapshot, not the value tapped in the sheet.
    expect(find.text('Riyadh (GMT+3)'), findsOneWidget);
    expect(find.text('Dubai (GMT+4)'), findsNothing);
  });

  testWidgets('a failed save keeps the old zone and says so', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => familyWithZone(zone: 'Asia/Dubai', offset: 240),
      'PATCH /v1/family/me': (_) => const FakeHttpError(500, {'error': 'boom'}),
    });

    await pumpSettings(tester, api);
    final row = find.byKey(const ValueKey('settingsRow-timeZone'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('settingsTimezoneSearch')), 'Riyadh');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Riyadh (GMT+3)'));
    await flushFakeHttp(tester);

    expect(find.text("Couldn't update time zone. Check your connection and try again."), findsOneWidget);
    expect(find.text('Dubai (GMT+4)'), findsOneWidget);
    expect(find.text('Riyadh (GMT+3)'), findsNothing);
  });

  testWidgets('with no zone set the row keeps the approved offset label and opens the picker', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => familyWithZone(offset: 0),
    });

    await pumpSettings(tester, api);
    final row = find.byKey(const ValueKey('settingsRow-timeZone'));
    await tester.ensureVisible(row);
    expect(find.textContaining('UTC+0'), findsOneWidget, reason: 'the test host is UTC');

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('Choose time zone'), findsOneWidget);
  });
}

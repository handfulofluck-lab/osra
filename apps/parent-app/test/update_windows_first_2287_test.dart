import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #2287: the computer's card tells the parent why OSRA Kids stays old there. Mutants: show it for every update status;
/// never show it; show it while the computer has not come back after a restart of protection.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final (status, awaiting, shown) in const [
    ('windows_too_old', false, true),
    ('windows_too_old', true, false),
    ('update_stale', false, false),
    ('something_new', false, false),
    (null, false, false),
  ]) {
    testWidgets('update status $status${awaiting ? ', awaiting restart' : ''}: ${shown ? 'told' : 'silent'}',
        (tester) async {
      tester.view.physicalSize = const Size(400, 5000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes(familyMe: {
            ...familyMeTwoChildren(),
            'devices': [
              {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'windows',
                'model': 'Test laptop',
                'osVersion': '10.0.19045',
                'status': 'online',
                if (awaiting) 'awaitingRestart': true,
                'setup': {
                  'reportedAt': '2026-12-25T06:00:00.000Z',
                  'stale': false,
                  'features': {'web_filter': 'ready'},
                  'missing': <String>[],
                  if (status != null) 'updateStatus': status,
                },
              },
            ],
          }))),
        ],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
      ));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.textContaining('Test laptop'), findsWidgets);
      expect(find.text('Update Windows first'), shown ? findsOneWidget : findsNothing);
      expect(find.text("OSRA Kids can't update on this computer until Windows has all its updates."),
          shown ? findsOneWidget : findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

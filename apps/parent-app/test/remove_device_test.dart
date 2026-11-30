import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('confirmation deletes once, refreshes, and removes the card', (tester) async {
    final fixture = await _pump(tester);

    await _openConfirmation(tester);
    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(find.text('Remove Pixel 7a?'), findsOneWidget);
    expect(
      find.text('This phone will stop being protected. To use it again, you must pair it again.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(1));
    expect(fixture.api.calls('GET', '/v1/family/me').length, greaterThanOrEqualTo(2));
    expect(find.text('Pixel 7a'), findsNothing);
    expect(find.text('Pixel 7a was removed.'), findsOneWidget);
  });

  testWidgets('cancel keeps the device and sends nothing', (tester) async {
    final fixture = await _pump(tester);

    await _openConfirmation(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(find.text('Pixel 7a'), findsOneWidget);
    expect(find.text('Remove Pixel 7a?'), findsNothing);
  });

  testWidgets('permission refusal keeps the device and shows the existing message', (tester) async {
    final fixture = await _pump(
      tester,
      deleteHandler: (_) => const FakeHttpError(403, {
        'error': 'permission_required',
        'permission': 'devices',
      }),
    );

    await _openConfirmation(tester);
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(1));
    expect(find.text('Your family owner can give you access to this.'), findsOneWidget);
    expect(find.text('Pixel 7a'), findsOneWidget);
  });

  testWidgets('Arabic confirmation uses localized copy and cancel sends nothing', (tester) async {
    final fixture = await _pump(
      tester,
      locale: const Locale('ar'),
      size: const Size(320, 900),
    );

    await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إزالة الجهاز'));
    await tester.pumpAndSettle();

    expect(find.text('إزالة Pixel 7a؟'), findsOneWidget);
    expect(
      find.text('ستتوقف حماية هذا الهاتف. لاستخدامه مرة أخرى، يجب إقرانه من جديد.'),
      findsOneWidget,
    );
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(tester.takeException(), isNull);
  });
}

Future<_RemoveDeviceFixture> _pump(
  WidgetTester tester, {
  FakeRoute? deleteHandler,
  Locale locale = const Locale('en'),
  Size size = const Size(800, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final fixture = _RemoveDeviceFixture(deleteHandler: deleteHandler);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiClientProvider.overrideWithValue(fixture.api)],
    child: localizedTestApp(
      const ChildDetailScreen(childId: 'child-1'),
      locale: locale,
      textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
    ),
  ));
  await tester.pumpAndSettle();
  return fixture;
}

Future<void> _openConfirmation(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Remove device'));
  await tester.pumpAndSettle();
}

class _RemoveDeviceFixture {
  Map<String, dynamic> family = familyMeTwoChildren();
  late final FakeApiClient api;

  _RemoveDeviceFixture({FakeRoute? deleteHandler}) {
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family,
      'DELETE /v1/devices/dev-1': deleteHandler ?? _delete,
    });
  }

  Object _delete(RecordedRequest _) {
    family = {
      ...family,
      'devices': (family['devices'] as List)
          .where((device) => device is Map && device['id'] != 'dev-1')
          .toList(),
    };
    return {'ok': true};
  }
}

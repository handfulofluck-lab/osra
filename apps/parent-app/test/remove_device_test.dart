import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart' show shouldRefreshOn401;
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

  test('shouldRefreshOn401 (#742) returns false on 401 reauth_failed and mfa_reenroll_required from DELETE /v1/devices/:id', () {
    for (final code in ['reauth_failed', 'mfa_reenroll_required']) {
      final opts = RequestOptions(path: '/v1/devices/dev-1', method: 'DELETE');
      final res = Response<dynamic>(
        requestOptions: opts,
        statusCode: 401,
        data: {'error': code},
      );
      expect(shouldRefreshOn401(opts, res), isFalse);
    }
  });

  // Mutant (#742): enabling removeDeviceConfirmButton with empty password or omitting
  // the `{password}` payload from DELETE /v1/devices/:id breaks this test.
  testWidgets('confirmation requires password, sends proof, refreshes, and removes the card', (tester) async {
    final fixture = await _pump(tester);

    await _openConfirmation(tester);
    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(find.text('Remove \u2068Pixel 7a\u2069?'), findsOneWidget);
    expect(
      find.text('This phone will stop being protected. To use it again, you must pair it again.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('removeDevicePasswordField')), findsOneWidget);
    expect(find.byKey(const ValueKey('removeDeviceCodeField')), findsNothing);

    // Tapping confirm with empty password must be disabled and send nothing.
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();
    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('removeDevicePasswordField')),
      'CorrectHorseBatteryStaple!',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    final calls = fixture.api.calls('DELETE', '/v1/devices/dev-1');
    expect(calls, hasLength(1));
    expect(calls.single.body, {'password': 'CorrectHorseBatteryStaple!'});
    expect(fixture.api.calls('GET', '/v1/family/me').length, greaterThanOrEqualTo(2));
    expect(find.text('Pixel 7a'), findsNothing);
    expect(find.text('\u2068Pixel 7a\u2069 was removed.'), findsOneWidget);
  });

  testWidgets('wrong password (401 reauth_failed) keeps dialog open, shows inline error, and allows retry', (tester) async {
    var attempts = 0;
    late _RemoveDeviceFixture fixture;
    fixture = await _pump(
      tester,
      deleteHandler: (req) {
        attempts++;
        if (attempts == 1) {
          return const FakeHttpError(401, {'error': 'reauth_failed'});
        }
        return fixture._delete(req);
      },
    );

    await _openConfirmation(tester);
    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'WrongPass!');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('removeDeviceError')), findsOneWidget);
    expect(find.text('That password or code is not right. Nothing was removed.'), findsOneWidget);
    expect(find.text('Remove \u2068Pixel 7a\u2069?'), findsOneWidget);
    expect(find.text('Pixel 7a'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'RightPass!');
    await tester.pump();
    expect(find.byKey(const ValueKey('removeDeviceError')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(2));
    expect(find.text('Pixel 7a'), findsNothing);
    expect(find.text('\u2068Pixel 7a\u2069 was removed.'), findsOneWidget);
  });

  testWidgets('rate limit (429) shows inline rate-limit sentence and keeps the device', (tester) async {
    final fixture = await _pump(
      tester,
      deleteHandler: (_) => const FakeHttpError(429, {'error': 'rate_limited'}),
    );

    await _openConfirmation(tester);
    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'SomePass!');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('removeDeviceError')), findsOneWidget);
    expect(
      find.text('Too many attempts. Wait a few minutes and try again. Nothing was removed.'),
      findsOneWidget,
    );
    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(1));
    expect(find.text('Pixel 7a'), findsOneWidget);
  });

  testWidgets('MFA-enabled parent sees authenticator code field and sends normalized Arabic digits', (tester) async {
    final fixture = await _pump(tester, mfaEnabled: true);

    await _openConfirmation(tester);
    expect(find.byKey(const ValueKey('removeDeviceCodeField')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'CorrectPass!');
    await tester.enterText(find.byKey(const ValueKey('removeDeviceCodeField')), '١٢٣٤٥٦');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    final calls = fixture.api.calls('DELETE', '/v1/devices/dev-1');
    expect(calls, hasLength(1));
    expect(calls.single.body, {'password': 'CorrectPass!', 'mfaCode': '123456'});
    expect(find.text('Pixel 7a'), findsNothing);
  });

  testWidgets('cancel keeps the device and sends nothing', (tester) async {
    final fixture = await _pump(tester);

    await _openConfirmation(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(find.text('Pixel 7a'), findsOneWidget);
    expect(find.text('Remove \u2068Pixel 7a\u2069?'), findsNothing);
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
    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'SomePass!');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(1));
    expect(find.text('Your family owner can give you access to this.'), findsOneWidget);
    expect(find.text('Pixel 7a'), findsOneWidget);
  });

  testWidgets('guardian without devices permission cannot open Remove device', (tester) async {
    await _pump(
      tester,
      parent: const {'role': 'guardian', 'permissions': <String>['alerts']},
    );

    expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsNothing);
  });

  testWidgets('guardian with devices permission keeps Remove device', (tester) async {
    await _pump(
      tester,
      parent: const {'role': 'guardian', 'permissions': <String>['devices']},
    );

    expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsOneWidget);
  });

  testWidgets('co-parent without devices permission cannot open Remove device', (tester) async {
    await _pump(
      tester,
      parent: const {'role': 'co-parent', 'permissions': <String>['alerts']},
    );

    expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsNothing);
  });

  testWidgets('co-parent with devices permission keeps Remove device', (tester) async {
    await _pump(
      tester,
      parent: const {'role': 'co-parent', 'permissions': <String>['devices']},
    );

    expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsOneWidget);
  });

  testWidgets('Arabic confirmation uses localized copy, shows password field, and cancel sends nothing', (tester) async {
    final fixture = await _pump(
      tester,
      locale: const Locale('ar'),
      size: const Size(320, 900),
    );

    await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إزالة الجهاز'));
    await tester.pumpAndSettle();

    expect(find.text('إزالة \u2068Pixel 7a\u2069؟'), findsOneWidget);
    expect(
      find.text('ستتوقف حماية هذا الهاتف. لاستخدامه مرة أخرى، يجب إقرانه من جديد.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('removeDevicePasswordField')), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  // Mutant: keeping the battery Chip and PopupMenuButton together in ListTile.trailing
  // triggers "Trailing widget consumes the entire tile width" at 320 px and 3.1x text scale.
  // Also verifies the re-auth dialog with MFA field renders cleanly at 320x568 scale=3.1.
  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets(
      'device card and re-auth dialog fit at 320x568 scale=3.1 (${locale.languageCode})',
      (tester) async {
        await _pump(
          tester,
          locale: locale,
          size: const Size(320, 568),
          textScale: 3.1,
          mfaEnabled: true,
        );

        expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsOneWidget);
        expect(find.text('55%'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(locale.languageCode == 'ar' ? 'إزالة الجهاز' : 'Remove device'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('removeDevicePasswordField')), findsOneWidget);
        expect(find.byKey(const ValueKey('removeDeviceCodeField')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Future<_RemoveDeviceFixture> _pump(
  WidgetTester tester, {
  FakeRoute? deleteHandler,
  bool mfaEnabled = false,
  Map<String, dynamic>? parent,
  Locale locale = const Locale('en'),
  Size size = const Size(800, 1600),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final fixture = _RemoveDeviceFixture(
    deleteHandler: deleteHandler,
    mfaEnabled: mfaEnabled,
    parent: parent,
  );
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
  late Map<String, dynamic> family;
  late final FakeApiClient api;

  _RemoveDeviceFixture({
    FakeRoute? deleteHandler,
    bool mfaEnabled = false,
    Map<String, dynamic>? parent,
  }) {
    final base = familyMeTwoChildren();
    final mergedParent = Map<String, dynamic>.from(base['parent'] as Map);
    mergedParent['mfaEnabled'] = mfaEnabled;
    if (parent != null) mergedParent.addAll(parent);
    family = {...base, 'parent': mergedParent};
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

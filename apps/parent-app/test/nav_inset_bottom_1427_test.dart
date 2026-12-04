import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/consent_screen.dart';
import 'package:familyshield_parent/features/settings/delete_account_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

const _navBarBottom = 48.0;

void _configureView(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double bottomInset = _navBarBottom,
  double textScale = 1.0,
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = FakeViewPadding(bottom: bottomInset);
  tester.view.viewPadding = FakeViewPadding(bottom: bottomInset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

Future<void> _scrollToEnd(WidgetTester tester, Finder scrollableFinder) async {
  final scrollable = tester.state<ScrollableState>(scrollableFinder);
  scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final cfg in [
    (locale: const Locale('en'), size: const Size(390, 844), scale: 1.0),
    (locale: const Locale('ar'), size: const Size(320, 568), scale: 2.0),
  ]) {
    testWidgets(
      '#1427 Remove child button stays above 3-button nav bar (${cfg.locale.languageCode} ${cfg.size.width.toInt()}x${cfg.size.height.toInt()} ${cfg.scale}x)',
      (tester) async {
        _configureView(tester, size: cfg.size, textScale: cfg.scale);
        final api = FakeApiClient(standardRoutes());

        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            const ChildDetailScreen(childId: 'child-1'),
            locale: cfg.locale,
          ),
        ));
        await tester.pumpAndSettle();

        final removeBtn = find.byKey(const ValueKey('removeChildEntryButton'));
        await _scrollToEnd(
          tester,
          find.ancestor(of: removeBtn, matching: find.byType(Scrollable)).first,
        );

        expect(removeBtn, findsOneWidget);
        final rect = tester.getRect(removeBtn);
        expect(
          rect.bottom,
          lessThanOrEqualTo(cfg.size.height - _navBarBottom),
          reason:
              'Remove child button bottom (${rect.bottom}) overlaps 3-button nav bar top (${cfg.size.height - _navBarBottom})',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('#1427 DeleteAccountScreen bottom buttons stay above 3-button nav bar', (tester) async {
    const size = Size(390, 620);
    _configureView(tester, size: size);
    final api = FakeApiClient(standardRoutes());

    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const DeleteAccountScreen()),
    ));
    await tester.pumpAndSettle();

    await _scrollToEnd(tester, find.byType(Scrollable).first);

    final cancelRect = tester.getRect(find.byKey(const ValueKey('deleteAccountCancel')));
    final submitRect = tester.getRect(find.byKey(const ValueKey('deleteAccountSubmit')));
    expect(submitRect.bottom, lessThanOrEqualTo(size.height - _navBarBottom));
    expect(cancelRect.bottom, lessThanOrEqualTo(size.height - _navBarBottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('#1427 ConsentRevokeScreen bottom buttons stay above 3-button nav bar', (tester) async {
    const size = Size(390, 620);
    _configureView(tester, size: size);
    final api = FakeApiClient(standardRoutes());

    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const ConsentRevokeScreen(childId: 'child-1', childName: 'Maya'),
      ),
    ));
    await tester.pumpAndSettle();

    await _scrollToEnd(tester, find.byType(Scrollable).first);

    final confirmRect = tester.getRect(find.byKey(const ValueKey('consentRevokeConfirm')));
    final cancelRect = tester.getRect(find.byKey(const ValueKey('consentRevokeCancel')));
    expect(confirmRect.bottom, lessThanOrEqualTo(size.height - _navBarBottom));
    expect(cancelRect.bottom, lessThanOrEqualTo(size.height - _navBarBottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('#1427 ConsentScreen withdraw card stays above 3-button nav bar', (tester) async {
    const size = Size(390, 568);
    _configureView(tester, size: size);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/children/child-1/consent': (_) => {
            'state': 'active',
            'jurisdiction': 'AE',
            'current': {
              'id': 'cons-1',
              'jurisdiction': 'AE',
              'version': '2026-10',
              'method': 'checkbox',
              'grantedAt': '2026-10-01T10:00:00.000Z',
              'expiresAt': '2027-10-01T10:00:00.000Z',
            },
            'records': [
              {
                'id': 'cons-1',
                'jurisdiction': 'AE',
                'version': '2026-10',
                'method': 'checkbox',
                'grantedAt': '2026-10-01T10:00:00.000Z',
                'expiresAt': '2027-10-01T10:00:00.000Z',
              },
            ],
          },
    });

    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ConsentScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    await _scrollToEnd(tester, find.byType(Scrollable).first);

    final withdrawBtn = find.byKey(const ValueKey('consentRevokeButton'));
    expect(withdrawBtn, findsOneWidget);
    final rect = tester.getRect(withdrawBtn);
    expect(rect.bottom, lessThanOrEqualTo(size.height - _navBarBottom));
    expect(tester.takeException(), isNull);
  });
}

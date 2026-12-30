import 'package:familyshield_parent/widgets/layout_helpers.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/rename_device_sheet.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/push/restart_alert_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

Map<String, dynamic> _familyWithDevice({
  String role = 'owner',
  List<String> permissions = const ['devices', 'alerts', 'rules'],
  String? displayName,
  String model = 'Pixel 7a',
  String childName = 'Alex',
}) {
  final base = familyMeTwoChildren();
  final parent = Map<String, dynamic>.from(base['parent'] as Map)
    ..['role'] = role
    ..['permissions'] = permissions;
  final children = [
    for (final c in (base['children'] as List).cast<Map>())
      if (c['id'] == 'child-1')
        {...c, 'displayName': childName}
      else
        Map<String, dynamic>.from(c),
  ];
  final devices = [
    for (final d in (base['devices'] as List).cast<Map>())
      if (d['id'] == 'dev-1')
        {
          ...d,
          'model': model,
          'displayName': displayName,
          'platform': 'android',
          'osVersion': '14',
          'status': 'online',
        }
      else
        Map<String, dynamic>.from(d),
  ];
  return {...base, 'parent': parent, 'children': children, 'devices': devices};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('Rename device model & formatting helpers (#1574)', () {
    test('Device.fromJson parses displayName and resolves effectiveName', () {
      final unnamed = Device.fromJson({
        'id': 'd1',
        'childId': 'c1',
        'platform': 'android',
        'model': 'Pixel 7a',
        'osVersion': '14',
        'status': 'online',
      });
      expect(unnamed.displayName, isNull);
      expect(unnamed.hasCustomName, isFalse);
      expect(unnamed.effectiveName, 'Pixel 7a');

      final named = Device.fromJson({
        'id': 'd1',
        'childId': 'c1',
        'platform': 'android',
        'model': 'Pixel 7a',
        'displayName': '  Kids tablet  ',
        'osVersion': '14',
        'status': 'online',
      });
      expect(named.displayName, 'Kids tablet');
      expect(named.hasCustomName, isTrue);
      expect(named.effectiveName, 'Kids tablet');

      final reset = named.withDisplayName(null);
      expect(reset.hasCustomName, isFalse);
      expect(reset.effectiveName, 'Pixel 7a');
    });

    test('validateDeviceNameInput enforces 1..30 graphemes and allows Arabic + emoji', () {
      expect(validateDeviceNameInput('   '), 'empty');
      expect(validateDeviceNameInput(''), 'empty');
      expect(validateDeviceNameInput('a' * 30), isNull);
      expect(validateDeviceNameInput('a' * 31), 'tooLong');
      expect(validateDeviceNameInput('هاتف المدرسة 📱'), isNull);
      expect(validateDeviceNameInput('Kids tablet'), isNull);
    });

    test('formatDeviceCardSubtitle keeps hardware model visible when renamed', () {
      const base = Device(
        id: 'd1',
        childId: 'c1',
        platform: 'android',
        model: 'Pixel 7a',
        osVersion: '14',
        status: 'online',
        batteryPct: 80,
      );
      expect(
        formatDeviceCardSubtitle(
          device: base,
          platformLabel: 'Android 14',
          statusLabel: 'online',
        ),
        'Android 14 · online',
      );

      final renamed = base.withDisplayName('Kids tablet');
      expect(
        formatDeviceCardSubtitle(
          device: renamed,
          platformLabel: 'Android 14',
          statusLabel: 'online',
        ),
        '${firstStrongIsolate('Pixel 7a')} · Android 14 · online',
      );
    });

    // The computer sends `Environment.OSVersion.VersionString`. Windows 11 calls itself 10.0 too.
    test('a computer reads Windows once, 10 or 11 by its build', () {
      String label(String version) => formatDevicePlatformLabel('windows', version);
      expect(label('Microsoft Windows NT 10.0.19045.0'), 'Windows 10');
      expect(label('windows 10.0.19045'), 'Windows 10');
      expect(label('10.0.19045.6456'), 'Windows 10');
      expect(label('Microsoft Windows NT 10.0.21999.0'), 'Windows 10');
      expect(label('Microsoft Windows NT 10.0.22000.0'), 'Windows 11');
      expect(label('Microsoft Windows NT 10.0.26200.0'), 'Windows 11');
      expect(formatDevicePlatformLabel(' Windows ', 'Microsoft Windows NT 10.0.26200.0'), 'Windows 11');
      // Without a build nobody can tell 10 from 11, so the card doesn't guess.
      for (final unknown in ['', '  ', '11', 'Microsoft Windows NT 6.3.9600.0', '110.0.22000']) {
        expect(label(unknown), 'Windows', reason: unknown);
      }
      expect(formatDevicePlatformLabel('macos', '15.2'), 'macOS 15.2');
    });

    test('formatChildDeviceHeader and RestartAlertText isolate Arabic names with FSI', () {
      const arDevice = Device(
        id: 'd1',
        childId: 'c1',
        platform: 'android',
        model: 'Pixel 7a',
        displayName: 'هاتف المدرسة',
        osVersion: '14',
        status: 'online',
        batteryPct: 80,
      );
      expect(
        formatChildDeviceHeader('سارة', arDevice),
        '${firstStrongIsolate('سارة')} · ${firstStrongIsolate('هاتف المدرسة')}',
      );
      expect(
        formatChildDeviceHeader(
          'Alex',
          arDevice.withDisplayName('Kids tablet'),
        ),
        '${firstStrongIsolate('Alex')} · ${firstStrongIsolate('Kids tablet')}',
      );

      final restart = RestartAlertText(
        model: 'هاتف المدرسة',
        bootedAt: DateTime.utc(2026, 12, 7, 10, 0),
        gapMinutes: 5,
        timeZone: 'Asia/Dubai',
      );
      final arBody = restart.format(
        AppLocalizationsAr(),
        localeName: 'ar', use24Hour: true,
        now: DateTime.utc(2026, 12, 7, 10, 10),
      );
      expect(arBody, contains(firstStrongIsolate('هاتف المدرسة')));
      expect(arBody, isNot(contains(ltrIsolate('هاتف المدرسة'))));
    });
  });

  group('Rename device UI flow on Child Overview (#1574)', () {
    testWidgets(
      'menu places Rename device above red Remove device, saves with immediate update and 4 s Undo',
      (tester) async {
        String? serverDisplayName;
        final patchPayloads = <Map<String, dynamic>>[];

        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/family/me': (_) => _familyWithDevice(displayName: serverDisplayName),
          'PATCH /v1/devices/dev-1': (req) {
            final body = Map<String, dynamic>.from(req.body as Map);
            patchPayloads.add(body);
            serverDisplayName = body['displayName'] as String?;
            return {
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Pixel 7a',
              'displayName': serverDisplayName,
              'osVersion': '14',
              'status': 'online',
            };
          },
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
          ),
        );
        await tester.pumpAndSettle();

        // Initially shows model name and platform/status subtitle.
        expect(find.byKey(const ValueKey('deviceCardTitle-dev-1')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardTitle-dev-1'))).data,
          'Pixel 7a',
        );
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardSubtitle-dev-1'))).data,
          'Android 14 · online',
        );

        // Open ⋮ menu: Rename device sits directly above Remove device (red).
        await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();

        final renameItem = find.byKey(const ValueKey('renameDeviceMenuItem-dev-1'));
        final removeItem = find.byKey(const ValueKey('removeDeviceMenuItem-dev-1'));
        expect(renameItem, findsOneWidget);
        expect(removeItem, findsOneWidget);
        expect(
          tester.getTopLeft(renameItem).dy,
          lessThan(tester.getTopLeft(removeItem).dy),
        );
        final removeText = tester.widget<Text>(
          find.descendant(of: removeItem, matching: find.text('Remove device')),
        );
        final expectedErrorColor = Theme.of(
          tester.element(removeItem),
        ).colorScheme.error;
        expect(removeText.style?.color, expectedErrorColor);

        // Open sheet.
        await tester.tap(renameItem);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('renameDeviceSheetScroll')), findsOneWidget);
        expect(find.text('Rename device'), findsOneWidget);
        expect(find.text('Device name'), findsOneWidget);
        expect(find.text('Only you and your co-parent see this name.'), findsOneWidget);
        // No custom name yet -> "Use model name" link must be hidden.
        expect(find.byKey(const ValueKey('renameDeviceUseModelButton')), findsNothing);

        // Prefilled with Pixel 7a and selected all; Save is disabled while unchanged.
        final field = tester.widget<TextField>(
          find.byKey(const ValueKey('renameDeviceTextField')),
        );
        expect(field.controller?.text, 'Pixel 7a');
        expect(field.controller?.selection.baseOffset, 0);
        expect(field.controller?.selection.extentOffset, 'Pixel 7a'.length);
        expect(
          tester.widget<FilledButton>(find.byKey(const ValueKey('renameDeviceSaveButton'))).onPressed,
          isNull,
        );

        // Empty input shows error and keeps Save disabled.
        await tester.enterText(find.byKey(const ValueKey('renameDeviceTextField')), '   ');
        await tester.pump();
        expect(find.text('Enter a name for the device.'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byKey(const ValueKey('renameDeviceSaveButton'))).onPressed,
          isNull,
        );

        // Over 30 chars shows error and keeps Save disabled.
        await tester.enterText(
          find.byKey(const ValueKey('renameDeviceTextField')),
          'This device name is definitely way too long',
        );
        await tester.pump();
        expect(find.text('Use up to 30 characters.'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byKey(const ValueKey('renameDeviceSaveButton'))).onPressed,
          isNull,
        );

        // Valid name enables Save.
        await tester.enterText(
          find.byKey(const ValueKey('renameDeviceTextField')),
          '  Kids tablet  ',
        );
        await tester.pump();
        expect(
          tester.widget<FilledButton>(find.byKey(const ValueKey('renameDeviceSaveButton'))).onPressed,
          isNotNull,
        );

        await tester.tap(find.byKey(const ValueKey('renameDeviceSaveButton')));
        await tester.pumpAndSettle();

        expect(patchPayloads, [{'displayName': 'Kids tablet'}]);
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardTitle-dev-1'))).data,
          'Kids tablet',
        );
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardSubtitle-dev-1'))).data,
          '${firstStrongIsolate('Pixel 7a')} · Android 14 · online',
        );
        expect(find.text('Device renamed'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        // Tap Undo -> restores previous null displayName.
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        expect(patchPayloads.last, {'displayName': null});
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardTitle-dev-1'))).data,
          'Pixel 7a',
        );
      },
    );

    testWidgets(
      'shows "Use model name" link only when custom name is set and resets to null',
      (tester) async {
        String? serverDisplayName = 'Kids tablet';
        final patchPayloads = <Map<String, dynamic>>[];

        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/family/me': (_) => _familyWithDevice(displayName: serverDisplayName),
          'PATCH /v1/devices/dev-1': (req) {
            final body = Map<String, dynamic>.from(req.body as Map);
            patchPayloads.add(body);
            serverDisplayName = body['displayName'] as String?;
            return {
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Pixel 7a',
              'displayName': serverDisplayName,
              'osVersion': '14',
              'status': 'online',
            };
          },
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
        await tester.pumpAndSettle();

        final useModelButton = find.byKey(const ValueKey('renameDeviceUseModelButton'));
        expect(useModelButton, findsOneWidget);
        expect(
          find.text('Use model name (${isolateDeviceLabel('Pixel\u00A07a')})'),
          findsOneWidget,
        );

        await tester.tap(useModelButton);
        await tester.pumpAndSettle();

        expect(patchPayloads, [{'displayName': null}]);
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('deviceCardTitle-dev-1'))).data,
          'Pixel 7a',
        );
      },
    );

    testWidgets('rolls back card title and shows error snackbar when PATCH fails', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => _familyWithDevice(displayName: 'Old tablet'),
        'PATCH /v1/devices/dev-1': (_) =>
            const FakeHttpError(500, {'error': 'internal_error'}),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('renameDeviceTextField')),
        'New tablet',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('renameDeviceSaveButton')));
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(const ValueKey('deviceCardTitle-dev-1'))).data,
        'Old tablet',
      );
      expect(
        find.text(
          "Couldn't rename the device. Check your internet connection and try again.",
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'custom Arabic device name renders in AlertDetailScreen and PermissionsScreen, and Save clears keyboard at 320/200',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        tester.view.viewInsets = FakeViewPadding.zero;
        addTearDown(() {
          tester.view.resetViewInsets();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/family/me': (_) => _familyWithDevice(
                displayName: 'هاتف المدرسة',
                childName: 'سارة',
              ),
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(
              const ChildDetailScreen(childId: 'child-1'),
              locale: const Locale('ar'),
              textDirection: TextDirection.rtl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
        await tester.ensureVisible(menuFinder);
        await tester.pumpAndSettle();
        await tester.tap(menuFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
        await tester.pumpAndSettle();

        // Simulate keyboard rising once the bottom sheet's autofocus field opens.
        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        await tester.pumpAndSettle();

        final saveFinder = find.byKey(const ValueKey('renameDeviceSaveButton'));
        await tester.ensureVisible(saveFinder);
        await tester.pumpAndSettle();
        expect(saveFinder, findsOneWidget);
        final saveRect = tester.getRect(saveFinder);
        expect(saveRect.bottom, lessThanOrEqualTo(568.0 - 220.0 + 1.0));
        expect(tester.takeException(), isNull);

        // PermissionsScreen shows Arabic custom name + hardware model subtitle.
        tester.view.resetViewInsets();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(
              const PermissionsScreen(),
              locale: const Locale('ar'),
              textDirection: TextDirection.rtl,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('${firstStrongIsolate('سارة')} · ${firstStrongIsolate('هاتف المدرسة')}'),
          findsOneWidget,
        );

        // AlertDetailScreen shows Arabic custom name in header.
        final alert = Alert(
          id: 'alert-1',
          childId: 'child-1',
          deviceId: 'dev-1',
          category: 'tamper',
          severity: 'warning',
          title: 'Device check',
          body: 'Protection changed.',
          createdAt: DateTime.utc(2026, 12, 7, 10, 0),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(
              AlertDetailScreen(alertId: alert.id, initialAlert: alert),
              locale: const Locale('ar'),
              textDirection: TextDirection.rtl,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(firstStrongIsolate('هاتف المدرسة')),
          findsWidgets,
        );
      },
    );
  });
}

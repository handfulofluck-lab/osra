import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/about_device_sheet.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1687 (ADR-0060): the child app's version and build behind the device card's three-dots menu.
///
/// Mutants: stop parsing `clientBuild` (the "0.2.0 (1788)" rows fail); show the rows without a
/// version (the "not reported" rows fail); hide the menu from a view-only parent (that row fails);
/// show the edition on iPhone (the iPhone row fails).

Future<void> _loadFontsWithArabicFallback() async {
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) {
      final loader = FontLoader('NotoNaskhArabic');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
      return;
    }
  }
}

const _reported = <String, dynamic>{
  'clientApp': 'child-android',
  'clientVersion': '0.2.0',
  'clientBuild': 1788,
  'clientFlavour': 'full',
  'clientChangedAt': '2026-12-09T08:30:00.000Z',
};

Map<String, dynamic> _family({
  Map<String, dynamic> client = _reported,
  String role = 'owner',
  List<String> permissions = const ['devices', 'alerts', 'rules'],
  String platform = 'android',
  String osVersion = '14',
  String? displayName,
  String childName = 'Alex',
}) {
  final base = familyMeTwoChildren();
  final parent = Map<String, dynamic>.from(base['parent'] as Map)
    ..['role'] = role
    ..['permissions'] = permissions;
  final children = [
    for (final c in (base['children'] as List).cast<Map>())
      if (c['id'] == 'child-1') {...c, 'displayName': childName} else Map<String, dynamic>.from(c),
  ];
  final devices = [
    for (final d in (base['devices'] as List).cast<Map>())
      if (d['id'] == 'dev-1')
        {
          ...d,
          'model': 'Pixel 7a',
          'displayName': displayName,
          'platform': platform,
          'osVersion': osVersion,
          'status': 'online',
          ...client,
        }
      else
        Map<String, dynamic>.from(d),
  ];
  return {...base, 'parent': parent, 'children': children, 'devices': devices};
}

Device _device(Map<String, dynamic> extra, {String platform = 'android', String osVersion = '14'}) =>
    Device.fromJson({
      'id': 'd1',
      'childId': 'c1',
      'platform': platform,
      'model': 'Pixel 7a',
      'osVersion': osVersion,
      'status': 'online',
      ...extra,
    });

String _text(WidgetTester tester, String key) {
  final row = tester.widget(find.byKey(ValueKey(key)));
  return row is Text ? row.data! : (row as dynamic).value as String;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _loadFontsWithArabicFallback();
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('Device model reads what the server knows about the app (#1687)', () {
    test('parses app, version, build, edition and the change date', () {
      final d = _device(_reported);
      expect(d.clientApp, 'child-android');
      expect(d.clientVersion, '0.2.0');
      expect(d.clientBuild, 1788);
      expect(d.clientFlavour, 'full');
      expect(d.clientChangedAt, DateTime.utc(2026, 12, 9, 8, 30));
      expect(aboutDeviceVersionText(d), '0.2.0 (1788)');
    });

    test('missing, blank or malformed fields are "not reported", never a guess', () {
      final d = _device({'clientApp': ' ', 'clientVersion': '', 'clientBuild': '1788', 'clientChangedAt': 'soon'});
      expect(d.clientApp, isNull);
      expect(d.clientVersion, isNull);
      expect(d.clientBuild, isNull);
      expect(d.clientChangedAt, isNull);
      expect(aboutDeviceVersionText(d), isNull);
      expect(aboutDeviceVersionText(_device(const {})), isNull);
      expect(aboutDeviceVersionText(_device({'clientVersion': '0.2.0'})), '0.2.0');
      expect(aboutDeviceVersionText(_device({'clientVersion': '0.2.0', 'clientBuild': 0})), '0.2.0');
    });

    test('a rename keeps the reported app', () {
      final renamed = _device(_reported).withDisplayName('School phone');
      expect(aboutDeviceVersionText(renamed), '0.2.0 (1788)');
      expect(renamed.clientApp, 'child-android');
      expect(renamed.clientFlavour, 'full');
      expect(renamed.clientChangedAt, isNotNull);
    });

    test('system and edition follow the Bureau ruling', () {
      final l10n = lookupAppLocalizations(const Locale('en'));
      expect(aboutDeviceSystem(_device(const {})), 'Android 14');
      expect(aboutDeviceSystem(_device(const {}, platform: 'ios', osVersion: '18.1')), 'iOS 18.1');
      expect(aboutDeviceSystem(_device(const {}, platform: 'macos', osVersion: '15.2')), 'macOS 15.2');
      expect(aboutDeviceSystem(_device(const {}, platform: 'windows', osVersion: '')), 'Windows');
      expect(aboutDeviceSystem(_device(const {}, platform: 'windows', osVersion: 'Microsoft Windows NT 10.0.19045.0')),
          'Windows 10 (10.0.19045)');
      expect(aboutDeviceSystem(_device(const {}, platform: 'windows', osVersion: 'Microsoft Windows NT 10.0.26200.0')),
          'Windows 11 (10.0.26200)');
      expect(aboutDeviceSystem(_device(const {}, platform: '', osVersion: '')), isNull);
      expect(aboutDeviceEdition(l10n, _device({'clientFlavour': 'full'})), 'Full');
      expect(aboutDeviceEdition(l10n, _device({'clientFlavour': 'play'})), 'Store');
      expect(aboutDeviceEdition(l10n, _device({'clientFlavour': 'weird'})), isNull);
      expect(aboutDeviceEdition(l10n, _device({'clientFlavour': 'full'}, platform: 'ios')), isNull);
      expect(aboutDeviceAppName(l10n, _device({'clientApp': 'child-ios'})), 'OSRA Kids');
      expect(aboutDeviceAppName(l10n, _device({'clientApp': 'agent-macos'})), 'OSRA');
      expect(aboutDeviceAppName(l10n, _device({'clientApp': 'parent-app'})), isNull);
    });

    test('all seven languages carry every string', () {
      for (final code in kSupportedLanguageCodes) {
        final l10n = lookupAppLocalizations(Locale(code));
        for (final s in [
          l10n.aboutDeviceMenu,
          l10n.aboutDeviceRowApp,
          l10n.aboutDeviceRowVersion,
          l10n.aboutDeviceRowEdition,
          l10n.aboutDeviceEditionFull,
          l10n.aboutDeviceEditionStore,
          l10n.aboutDeviceRowSystem,
          l10n.aboutDeviceNotReported,
          l10n.aboutDeviceAppKids,
        ]) {
          expect(s.trim(), isNotEmpty, reason: code);
        }
        expect(l10n.aboutDeviceAppUpdated('X1X'), contains('X1X'), reason: code);
      }
      final ar = lookupAppLocalizations(const Locale('ar'));
      expect(ar.aboutDeviceMenu, 'حول هذا الجهاز');
      expect(ar.aboutDeviceNotReported, 'لم يصل بعد. يظهر عند اتصال هذا الجهاز في المرة القادمة.');
    });
  });

  Future<void> openSheet(
    WidgetTester tester,
    Map<String, dynamic> family, {
    Locale locale = const Locale('en'),
  }) async {
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/family/me': (_) => family});
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          const ChildDetailScreen(childId: 'child-1'),
          locale: locale,
          textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menu = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }

  group('About this device on the child screen (#1687)', () {
    testWidgets('nothing new on the card; the entry sits after Rename and above Remove with a divider',
        (tester) async {
      await openSheet(tester, _family());
      final rename = find.byKey(const ValueKey('renameDeviceMenuItem-dev-1'));
      final about = find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1'));
      final remove = find.byKey(const ValueKey('removeDeviceMenuItem-dev-1'));
      expect(rename, findsOneWidget);
      expect(about, findsOneWidget);
      expect(remove, findsOneWidget);
      expect(find.descendant(of: about, matching: find.byIcon(Icons.info_outline)), findsOneWidget);
      expect(find.descendant(of: about, matching: find.text('About this device')), findsOneWidget);
      final divider = find.byType(PopupMenuDivider);
      expect(divider, findsOneWidget);
      expect(tester.getTopLeft(rename).dy, lessThan(tester.getTopLeft(about).dy));
      expect(tester.getTopLeft(about).dy, lessThan(tester.getTopLeft(divider).dy));
      expect(tester.getTopLeft(divider).dy, lessThan(tester.getTopLeft(remove).dy));
      // The card itself never shows the version.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.textContaining('1788'), findsNothing);
      expect(find.textContaining('0.2.0'), findsNothing);
    });

    testWidgets('reported: title is the device name, then app, version (build), edition, system, updated',
        (tester) async {
      await openSheet(tester, _family(displayName: 'School phone'));
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('aboutDeviceSheet-dev-1')), findsOneWidget);
      expect(_text(tester, 'aboutDeviceTitle'), isolateDeviceLabel('School phone'));
      expect(_text(tester, 'aboutDeviceApp'), 'OSRA Kids');
      expect(_text(tester, 'aboutDeviceVersion'), ltrIsolate('0.2.0 (1788)'));
      expect(_text(tester, 'aboutDeviceEdition'), 'Full');
      expect(_text(tester, 'aboutDeviceSystem'), ltrIsolate('Android 14'));
      expect(_text(tester, 'aboutDeviceUpdated'), 'App updated Dec 9, 2026');
      expect(find.byKey(const ValueKey('aboutDeviceNotReported')), findsNothing);
      // Order on screen.
      double y(String k) => tester.getTopLeft(find.byKey(ValueKey(k))).dy;
      expect(y('aboutDeviceTitle'), lessThan(y('aboutDeviceApp')));
      expect(y('aboutDeviceApp'), lessThan(y('aboutDeviceVersion')));
      expect(y('aboutDeviceVersion'), lessThan(y('aboutDeviceEdition')));
      expect(y('aboutDeviceEdition'), lessThan(y('aboutDeviceSystem')));
      expect(y('aboutDeviceSystem'), lessThan(y('aboutDeviceUpdated')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('store edition says Store; no change date means no "App updated" line', (tester) async {
      await openSheet(
        tester,
        _family(client: {..._reported, 'clientFlavour': 'play', 'clientChangedAt': null}),
      );
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(_text(tester, 'aboutDeviceEdition'), 'Store');
      expect(find.byKey(const ValueKey('aboutDeviceUpdated')), findsNothing);
    });

    testWidgets('iPhone: no Edition row, system reads iOS', (tester) async {
      await openSheet(
        tester,
        _family(
          client: {..._reported, 'clientApp': 'child-ios', 'clientFlavour': 'appstore'},
          platform: 'ios',
          osVersion: '18.1',
        ),
      );
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('aboutDeviceEdition')), findsNothing);
      expect(_text(tester, 'aboutDeviceSystem'), ltrIsolate('iOS 18.1'));
      expect(_text(tester, 'aboutDeviceApp'), 'OSRA Kids');
    });

    testWidgets('not reported: only the one sentence, no rows and no dashes', (tester) async {
      await openSheet(tester, _family(client: const {}));
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(
        _text(tester, 'aboutDeviceNotReported'),
        'Not reported yet. It shows after this device next connects.',
      );
      for (final k in ['aboutDeviceApp', 'aboutDeviceVersion', 'aboutDeviceEdition', 'aboutDeviceSystem', 'aboutDeviceUpdated']) {
        expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
      }
      expect(find.text('—'), findsNothing);
    });

    testWidgets('a view-only parent gets the menu with this one entry and nothing destructive', (tester) async {
      await openSheet(tester, _family(role: 'guardian', permissions: const ['alerts']));
      expect(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')), findsNothing);
      expect(find.byKey(const ValueKey('removeDeviceMenuItem-dev-1')), findsNothing);
      expect(find.byType(PopupMenuDivider), findsNothing);
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(_text(tester, 'aboutDeviceVersion'), ltrIsolate('0.2.0 (1788)'));
    });

    testWidgets('Arabic, right to left: Bureau wording, version and system stay left to right', (tester) async {
      await openSheet(tester, _family(displayName: 'هاتف المدرسة', childName: 'سارة'), locale: const Locale('ar'));
      expect(find.text('حول هذا الجهاز'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
      expect(find.text('تطبيق أسرة'), findsOneWidget);
      expect(find.text('الإصدار'), findsOneWidget);
      expect(find.text('النسخة'), findsOneWidget);
      expect(find.text('الكاملة'), findsOneWidget);
      expect(find.text('النظام'), findsOneWidget);
      expect(_text(tester, 'aboutDeviceVersion'), ltrIsolate('0.2.0 (1788)'));
      expect(_text(tester, 'aboutDeviceSystem'), ltrIsolate('Android 14'));
      expect(_text(tester, 'aboutDeviceUpdated'), startsWith('تاريخ تحديث التطبيق: '));
      expect(_text(tester, 'aboutDeviceTitle'), isolateDeviceLabel('هاتف المدرسة'));
      expect(tester.takeException(), isNull);
    });
  });

  group('frames (#1687)', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final isAr = locale.languageCode == 'ar';
      final lang = locale.languageCode;
      for (final dark in const [false, true]) {
        final mode = dark ? 'dark' : 'light';
        for (final compact in const [false, true]) {
          final sizeTag = compact ? '320_200' : '390_100';
          for (final state in const ['menu', 'reported', 'empty', 'viewonly_menu']) {
            testWidgets('frame $lang $mode $sizeTag $state', (tester) async {
              tester.view.physicalSize = compact ? const Size(320, 568) : const Size(390, 844);
              tester.view.devicePixelRatio = 1.0;
              tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
              addTearDown(() {
                tester.view.resetPhysicalSize();
                tester.view.resetDevicePixelRatio();
                tester.platformDispatcher.clearTextScaleFactorTestValue();
              });
              final family = _family(
                client: state == 'empty' ? const {} : _reported,
                role: state == 'viewonly_menu' ? 'guardian' : 'owner',
                permissions: state == 'viewonly_menu' ? const ['alerts'] : const ['devices', 'alerts', 'rules'],
                displayName: isAr ? 'هاتف المدرسة' : 'School phone',
                childName: isAr ? 'سارة' : 'Alex',
              );
              final api = FakeApiClient({...standardRoutes(), 'GET /v1/family/me': (_) => family});
              await tester.pumpWidget(ProviderScope(
                overrides: [apiClientProvider.overrideWithValue(api)],
                child: RepaintBoundary(
                  key: const ValueKey('frameRoot'),
                  child: localizedTestApp(
                    const ChildDetailScreen(childId: 'child-1'),
                    locale: locale,
                    theme: withFrameFonts(AppTheme.light),
                    darkTheme: withFrameFonts(AppTheme.dark),
                    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                    textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
                  ),
                ),
              ));
              await tester.pumpAndSettle();
              final menu = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
              await tester.ensureVisible(menu);
              await tester.pumpAndSettle();
              await tester.tap(menu);
              await tester.pumpAndSettle();
              if (state == 'reported' || state == 'empty') {
                await tester.tap(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')));
                await tester.pumpAndSettle();
              }
              await maybeCaptureFrame(tester, '1687_${lang}_${mode}_${sizeTag}_$state.png');
              expect(tester.takeException(), isNull);
            });
          }
        }
      }
    }
  });
}

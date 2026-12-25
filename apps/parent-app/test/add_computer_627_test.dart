import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/features/pairing/add_computer_screen.dart';
import 'package:familyshield_parent/features/pairing/computer_target.dart';
import 'package:familyshield_parent/features/pairing/install_link_sharer.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// "Add a computer" (ADR-0041 D5, #627). The pairing itself is the phone's and is covered by the P-05 tests;
/// these hold what is different for a computer.
class _FakeSharer implements InstallLinkSharer {
  _FakeSharer([this.outcome = InstallLinkShareOutcome.presented]);
  final InstallLinkShareOutcome outcome;
  final texts = <String>[];

  @override
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin}) async {
    texts.add(text);
    return outcome;
  }
}

const _sentence = 'Your child needs a standard account on this computer. An administrator can turn OSRA off.';

/// Lets the fake server answer. The waiting line spins forever, so `pumpAndSettle` would never end.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late int codesAsked;
  late Map<String, dynamic> claim;
  final decisions = <String>[];

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    codesAsked = 0;
    claim = {'status': 'waiting'};
    decisions.clear();
  });

  FakeApiClient api([Map<String, FakeRoute> more = const {}]) => FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/pair': (_) {
          codesAsked++;
          return {
            'code': '482916',
            'expiresAt': DateTime.now().add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          };
        },
        'GET /v1/devices/pair/482916/claim': (_) => claim,
        'POST /v1/devices/pair/claims/claim-1/approve': (_) {
          decisions.add('approve');
          return <String, dynamic>{};
        },
        'POST /v1/devices/pair/claims/claim-1/deny': (_) {
          decisions.add('deny');
          return <String, dynamic>{};
        },
        ...more,
      });

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    List<ComputerTarget> onOffer = ComputerTarget.values,
    InstallLinkSharer? sharer,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 1600),
    double textScale = 1,
    Map<String, FakeRoute> routes = const {},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api(routes)),
        computersOnOfferProvider.overrideWithValue(onOffer),
        if (sharer != null) installLinkSharerProvider.overrideWithValue(sharer),
      ],
      child: localizedTestApp(home, locale: locale),
    ));
    await _settle(tester);
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(_key(key));
    await tester.tap(_key(key));
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester);
  }

  Future<void> poll(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  const screen = AddComputerScreen(childId: 'child-1', computers: ComputerTarget.values);

  for (final (target, setting) in [
    (ComputerTarget.windows, 'Other users'),
    (ComputerTarget.mac, 'Users & Groups'),
  ]) {
    group(target.path, () {
      // Mutant: ask for the code on the account step, or skip that step.
      testWidgets('the sentence about the account comes before the code', (tester) async {
        await pump(tester, screen);
        await tap(tester, 'addComputer-${target.path}');
        expect(find.text(_sentence), findsOneWidget);
        expect(find.textContaining(setting), findsOneWidget);
        expect(find.textContaining("Your child shouldn't know its password."), findsOneWidget);
        expect(find.textContaining(RegExp(r'restart the (computer|Mac)\.$')), findsOneWidget);
        expect(codesAsked, 0);

        await tap(tester, 'addComputerShowCode');
        expect(codesAsked, 1);
        expect(find.textContaining('482 · 916'), findsOneWidget);
        expect(find.text('osratech.com/${target.path}'), findsOneWidget);
        await unmount(tester);
      });

      testWidgets('shares its own download page, and copies it when nothing can share', (tester) async {
        final copied = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text']);
          return null;
        });
        addTearDown(() =>
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
        final sharer = _FakeSharer(InstallLinkShareOutcome.unavailable);
        await pump(tester, screen, sharer: sharer);
        await tap(tester, 'addComputer-${target.path}');
        await tap(tester, 'addComputerShowCode');
        await tap(tester, 'p05SendInstallLinkButton');
        expect(sharer.texts.single, endsWith('\nhttps://osratech.com/${target.path}'));
        expect(copied, ['https://osratech.com/${target.path}']);
        await unmount(tester);
      });
    });
  }

  testWidgets('has no QR code and never says phone, from waiting to connected', (tester) async {
    void neverSaysPhone() {
      expect(find.textContaining(RegExp('phone', caseSensitive: false)), findsNothing);
      expect(_key('p05QrImage'), findsNothing);
    }

    await pump(tester, screen);
    await tap(tester, 'addComputer-windows');
    await tap(tester, 'addComputerShowCode');
    expect(find.text('Waiting for the computer…'), findsOneWidget);
    neverSaysPhone();

    claim = {'claimId': 'claim-1', 'status': 'pending', 'deviceName': 'Maya-PC'};
    await poll(tester);
    expect(find.textContaining('Maya-PC'), findsOneWidget);
    neverSaysPhone();

    await tap(tester, 'p05ConfirmLinkButton');
    expect(decisions, ['approve']);
    expect(find.text('Allowed. The computer is finishing pairing…'), findsOneWidget);
    neverSaysPhone();

    claim = {'claimId': 'claim-1', 'status': 'paired', 'deviceName': 'Maya-PC'};
    await poll(tester);
    expect(find.text('Computer connected.'), findsOneWidget);
    neverSaysPhone();
    await unmount(tester);
  });

  testWidgets('a declined computer gets its own words', (tester) async {
    await pump(tester, screen);
    await tap(tester, 'addComputer-mac');
    await tap(tester, 'addComputerShowCode');
    claim = {'claimId': 'claim-1', 'status': 'pending', 'deviceName': 'Maya-Mac'};
    await poll(tester);
    await tap(tester, 'p05DeclineButton');
    expect(decisions, ['deny']);
    expect(find.text('Declined. Make a new code to pair a computer.'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('Back goes one step at a time, by the arrow and by the phone', (tester) async {
    await pump(tester, screen);
    await tap(tester, 'addComputer-windows');
    await tap(tester, 'addComputerShowCode');
    await tester.tap(find.byType(BackButton));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(_sentence), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_key('addComputerChoose'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('with one computer on offer there is nothing to choose', (tester) async {
    await pump(tester, const AddComputerScreen(childId: 'child-1', computers: [ComputerTarget.windows]));
    expect(_key('addComputerChoose'), findsNothing);
    expect(find.text(_sentence), findsOneWidget);
    await unmount(tester);
  });

  // U46: at 200 % on a small phone the code and the address come first, whole and on one line.
  for (final locale in const [Locale('en'), Locale('ar'), Locale('fr')]) {
    testWidgets('the code and the address need no scrolling at 200 % (${locale.languageCode})', (tester) async {
      await pump(tester, screen, locale: locale, size: const Size(320, 640), textScale: 2);
      await tap(tester, 'addComputer-windows');
      await tap(tester, 'addComputerShowCode');
      for (final key in ['p05CodeText', 'addComputerAddress']) {
        expect(tester.getRect(_key(key)).bottom, lessThanOrEqualTo(640), reason: key);
      }
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });
  }

  group("on the child's page", () {
    Map<String, FakeRoute> withComputer(String? account, {String platform = 'windows'}) => {
          'GET /v1/family/me': (request) {
            final me = Map<String, dynamic>.from(standardRoutes()['GET /v1/family/me']!(request) as Map);
            final device = Map<String, dynamic>.from((me['devices'] as List).first as Map);
            return {
              ...me,
              'devices': [
                {
                  ...device,
                  'platform': platform,
                  'setup': {
                    'reportedAt': DateTime.now().toUtc().toIso8601String(),
                    'features': {if (account != null) 'child_account_admin': account},
                    'missing': <String>[],
                  },
                }
              ],
            };
          },
        };

    testWidgets('the button is there only when a computer is on offer', (tester) async {
      await pump(tester, const ChildDetailScreen(childId: 'child-1'), onOffer: const []);
      expect(_key('addComputerButton'), findsNothing);
      await unmount(tester);

      await pump(tester, const ChildDetailScreen(childId: 'child-1'));
      await tap(tester, 'addComputerButton');
      expect(find.text('Which computer does your child use?'), findsOneWidget);
      await unmount(tester);
    });

    // Mutant: warn on any report, or on none.
    for (final (account, platform, warns) in [
      ('degraded', 'windows', true),
      ('degraded', 'macos', true),
      ('ready', 'windows', false),
      (null, 'windows', false),
      ('degraded', 'android', false),
    ]) {
      testWidgets('$platform reporting $account ${warns ? 'warns' : 'does not warn'} about an administrator',
          (tester) async {
        await pump(tester, const ChildDetailScreen(childId: 'child-1'),
            routes: withComputer(account, platform: platform));
        expect(find.textContaining('is an administrator, so it can turn OSRA off'), warns ? findsOneWidget : findsNothing);
        await unmount(tester);
      });
    }
  });

  group('the setup report of a computer', () {
    Device computer({bool reported = true, bool stale = false, List<String> missing = const []}) => Device.fromJson({
          'id': 'dev-1',
          'childId': 'child-1',
          'platform': 'windows',
          'model': 'Maya-PC',
          'osVersion': '11',
          'status': 'online',
          'batteryPct': 0,
          'setup': {
            'reportedAt': reported ? '2026-12-20T09:15:00.000Z' : null,
            'stale': stale,
            'features': {'web_filter': 'ready'},
            'missing': missing,
          },
        });

    for (final (name, device, text) in [
      ('nothing missing', computer(), 'Every permission this computer needs is in place.'),
      ('something missing', computer(missing: ['web_filter']), 'What to fix on the computer'),
      ('an old report', computer(stale: true), 'the computer may not have caught up yet'),
      ('no report', computer(reported: false), 'This computer has not reported what it can do yet.'),
    ]) {
      testWidgets('$name: says computer, never phone', (tester) async {
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PhoneSetupSection(device: device)),
        ));
        await tester.pumpAndSettle();
        expect(find.textContaining(text), findsOneWidget);
        expect(find.textContaining(RegExp('phone', caseSensitive: false)), findsNothing);
      });
    }
  });

  test('a build offers only the computers it names', () {
    expect(computersNamed(''), isEmpty);
    expect(computersNamed('windows'), [ComputerTarget.windows]);
    expect(computersNamed('mac, windows'), ComputerTarget.values);
    expect(computersNamed('linux'), isEmpty);
  });

  test('every language has the same number of account steps for each computer', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      expect(l10n.addComputerMakeStandardWindows.split('\n'), hasLength(4), reason: '$locale');
      expect(l10n.addComputerMakeStandardMac.split('\n'), hasLength(4), reason: '$locale');
    }
  });
}

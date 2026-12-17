import 'dart:async';
import 'dart:ui' as ui;

import 'package:familyshield_parent/features/pairing/install_link_sharer.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1431 P-05 share-sheet contract (Kimi-Mac test plan accepted by Codex
/// `7773024996`; wording settled in `7773263925`).
///
/// These tests are intentionally failing first on the local branch: the
/// injectable [installLinkSharerProvider] seam and settled strings exist, while
/// `PairP05Screen._sendInstallLink` still only copies the link. They pin:
/// - success shares the localized guidance line + `\n` + `kInstallShareUrl`;
/// - a pending share disables the button so a second tap sends no duplicate;
/// - cancellation is distinct from failure/unavailable and never copies or
///   shows the copied snackbar;
/// - unavailable and failed sharing copy only the public URL and show the
///   existing localized snackbar;
/// - all seven locales use their own guidance line;
/// - no family, pairing, device or server data leaks into share text/clipboard;
/// - leaving the screen while a share is pending causes no stale snackbar or
///   exception.
///
/// Mutants: drop the in-flight guard/disabled button -> T2 fails with two
/// calls; treat cancelled like unavailable -> T3 writes clipboard/shows
/// snackbar; drop the copy fallback -> T4/T5 fail; hard-code English share
/// text -> T6 fails; include family/pairing data -> T7 fails; drop the mounted
/// guard before fallback -> T8 fails with a stale snackbar/copy.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const allLocales = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];

  late List<MethodCall> clipboardCalls;
  var failNextClipboardSet = false;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    clipboardCalls = <MethodCall>[];
    failNextClipboardSet = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardCalls.add(call);
        if (failNextClipboardSet) {
          failNextClipboardSet = false;
          throw PlatformException(code: 'clipboard_failed');
        }
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  void useTallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Future<void> flush(WidgetTester tester, {int frames = 12}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    // Let any fallback snackbar timer finish before disposing the tree.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  FakeApiClient buildApi() {
    final now = DateTime.now();
    return FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': '482913',
            'expiresAt': now
                .add(const Duration(minutes: 10))
                .toUtc()
                .toIso8601String(),
          },
      'GET /v1/devices/pair/482913/claim': (_) => {'status': 'waiting'},
    });
  }

  Widget buildP05({
    required FakeApiClient api,
    required InstallLinkSharer sharer,
    Locale locale = const Locale('en'),
    String childName = 'Zainab-Sentinel-9x',
    double? textScale,
  }) {
    final screen = PairingQrScreen(
      childId: 'child-1',
      childName: childName,
      onSkip: () {},
    );
    return ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
        installLinkSharerProvider.overrideWithValue(sharer),
      ],
      child: localizedTestApp(
        textScale == null
            ? screen
            : Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(textScale)),
                  child: screen,
                ),
              ),
        locale: locale,
      ),
    );
  }

  Future<void> pumpP05(
    WidgetTester tester,
    FakeApiClient api,
    InstallLinkSharer sharer, {
    Locale locale = const Locale('en'),
  }) async {
    useTallSurface(tester);
    await tester.pumpWidget(buildP05(api: api, sharer: sharer, locale: locale));
    await flush(tester);
    expect(find.byType(PairP05Screen), findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);
  }

  Future<void> tapSend(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('p05SendInstallLinkButton'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> setView(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<Rect> scrollSendIntoView(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('p05SendInstallLinkButton'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(button, findsOneWidget);
    return tester.getRect(button);
  }

  void expectOriginOnButton(Rect? origin, Rect buttonRect, Size view) {
    expect(origin, isNotNull);
    expect(origin!.isEmpty, isFalse);
    expect(origin.left, greaterThanOrEqualTo(0));
    expect(origin.top, greaterThanOrEqualTo(0));
    expect(origin.right, lessThanOrEqualTo(view.width));
    expect(origin.bottom, lessThanOrEqualTo(view.height));
    expect(origin, equals(buttonRect));
  }

  List<SemanticsData> collectExposedSemantics() {
    return find.semantics
        .byPredicate((node) => true)
        .evaluate()
        .map((node) => node.getSemanticsData())
        .toList();
  }

  List<String> exposedText(SemanticsData node) => <String>[
        node.label,
        node.hint,
        node.value,
      ];

  const forbiddenDetails = <String>[
    'Zainab-Sentinel-9x',
    'child-1',
    'Alex',
    'Sam',
    'family',
    'fam-1',
    '482913',
    '482 · 913',
    'Pixel 7a',
    'dev-1',
    'testserver',
    'http',
    '/install',
    '@',
    'jwt-token',
    'pairing code',
  ];

  void expectNoDetails(SemanticsData node, String tag) {
    final exposed = exposedText(node).join('|');
    for (final forbidden in forbiddenDetails) {
      expect(exposed.contains(forbidden), isFalse,
          reason: '$tag exposed "$forbidden" in [$exposed]');
    }
  }

  bool nodeExposesText(SemanticsData node, String needle) =>
      exposedText(node).any((part) => part.contains(needle));

  String describeExposed(SemanticsData node) =>
      'label=[${node.label}] hint=[${node.hint}] value=[${node.value}]';

  SemanticsNode uniqueButtonNode(String label, String tag) {
    final matches = find.semantics
        .byPredicate((n) => n.label == label)
        .evaluate()
        .toList();
    expect(matches, hasLength(1),
        reason:
            '$tag: exactly one exposed node must carry the localized button label');
    return matches.single;
  }

  void expectShareControlAndEnclosingClean(SemanticsNode node, String tag) {
    final data = node.getSemanticsData();
    expect(data.hint, isEmpty, reason: '$tag: hint must be empty');
    expect(data.value, isEmpty, reason: '$tag: value must be empty');
    expectNoDetails(data, tag);
    var ancestor = node.parent;
    var depth = 1;
    while (ancestor != null) {
      final d = ancestor.getSemanticsData();
      expect(d.label, isEmpty,
          reason:
              '$tag: enclosing L$depth node ${ancestor.id} must not add a label (${describeExposed(d)})');
      expect(d.hint, isEmpty,
          reason:
              '$tag: enclosing L$depth node ${ancestor.id} must not add a hint (${describeExposed(d)})');
      expect(d.value, isEmpty,
          reason:
              '$tag: enclosing L$depth node ${ancestor.id} must not add a value (${describeExposed(d)})');
      expectNoDetails(d, '$tag enclosing L$depth');
      ancestor = ancestor.parent;
      depth++;
    }
  }

  OutlinedButton sendButton(WidgetTester tester) => tester
      .widget<OutlinedButton>(find.byKey(const ValueKey('p05SendInstallLinkButton')));

  testWidgets('#1431 T1: Send install link shares localized line + newline + public URL, no copy/snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer();
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(sharer.shared.single, '${l.pairP05InstallShareText}\n$kInstallShareUrl');
    expect(clipboardCalls, isEmpty);
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);
    await unmount(tester);
  });

  testWidgets('#1431 T2: second tap while a share is pending sends no duplicate and button is disabled',
      (tester) async {
    final api = buildApi();
    final pending = Completer<InstallLinkShareOutcome>();
    final sharer = _FakeInstallLinkSharer()..pending = pending;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    expect(sharer.calls, 1);
    expect(sendButton(tester).onPressed, isNull,
        reason: 'the button must be disabled while a share is open');

    await tester.tap(
      find.byKey(const ValueKey('p05SendInstallLinkButton')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(sharer.calls, 1, reason: 'a second tap must not open another sheet');

    pending.complete(InstallLinkShareOutcome.presented);
    await flush(tester);
    expect(sendButton(tester).onPressed, isNotNull);

    sharer.pending = null;
    sharer.outcome = InstallLinkShareOutcome.presented;
    await tapSend(tester);
    await flush(tester);
    expect(sharer.calls, 2);
    expect(clipboardCalls, isEmpty);
    await unmount(tester);
  });

  testWidgets('#1431 T3: cancellation leaves clipboard unchanged and shows no snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..outcome = InstallLinkShareOutcome.cancelled;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(clipboardCalls, isEmpty, reason: 'cancel must not copy the link');
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing,
        reason: 'cancel must not show the copied snackbar');
    expect(sendButton(tester).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  testWidgets('#1431 T4: sharing unavailable copies only the public URL and shows the existing snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..outcome = InstallLinkShareOutcome.unavailable;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    final copy = clipboardCalls.where((c) => c.method == 'Clipboard.setData').toList();
    expect(copy, hasLength(1));
    expect((copy.single.arguments as Map)['text'], kInstallShareUrl);
    expect(find.text(l.pairP05InstallLinkCopied), findsOneWidget);
    expect(sendButton(tester).onPressed, isNotNull);
    await unmount(tester);
  });

  testWidgets('#1431 T5a: reported share failure falls back to copy + snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()..outcome = InstallLinkShareOutcome.failed;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(clipboardCalls, hasLength(1));
    expect((clipboardCalls.single.arguments as Map)['text'], kInstallShareUrl);
    expect(find.text(l.pairP05InstallLinkCopied), findsOneWidget);
    expect(sendButton(tester).onPressed, isNotNull);
    await unmount(tester);
  });

  testWidgets('#1431 T5b: platform exception falls back to copy + snackbar without escaping',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..error = PlatformException(code: 'share_failed', message: 'synthetic');
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(clipboardCalls, hasLength(1));
    expect((clipboardCalls.single.arguments as Map)['text'], kInstallShareUrl);
    expect(find.text(l.pairP05InstallLinkCopied), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(sendButton(tester).onPressed, isNotNull);
    await unmount(tester);
  });

  testWidgets('#1431 T6: all seven locales use their own settled guidance line and keep the URL on its own line',
      (tester) async {
    final en = lookupAppLocalizations(const Locale('en')).pairP05InstallShareText;
    for (final code in allLocales) {
      final locale = Locale(code);
      final api = buildApi();
      final sharer = _FakeInstallLinkSharer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await pumpP05(tester, api, sharer, locale: locale);

      await tapSend(tester);
      await flush(tester);

      final l = lookupAppLocalizations(locale);
      expect(l.pairP05InstallShareText.trim(), isNotEmpty, reason: code);
      expect(sharer.calls, 1, reason: code);
      expect(sharer.shared.single, '${l.pairP05InstallShareText}\n$kInstallShareUrl',
          reason: code);
      expect(find.text(l.pairP05SendInstallLink), findsOneWidget, reason: code);
      if (code != 'en') {
        expect(l.pairP05InstallShareText, isNot(en), reason: code);
      }
      expect(sharer.shared.single.endsWith('\n$kInstallShareUrl'), isTrue,
          reason: '$code: URL must be on its own final line');
      await unmount(tester);
    }
  });

  testWidgets('#1431 T7: share text and copy fallback contain no family, pairing, device or server data',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer();
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);
    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    final text = sharer.shared.single;
    expect(text, '${l.pairP05InstallShareText}\n$kInstallShareUrl');
    expect(RegExp(r'https?://[^\s]+').allMatches(text).map((m) => m.group(0)).toList(),
        [kInstallShareUrl]);

    // Exercise the fallback copy with the same synthetic screen contents.
    sharer.outcome = InstallLinkShareOutcome.unavailable;
    await tapSend(tester);
    await flush(tester);
    expect(sharer.calls, 2);
    expect(clipboardCalls, hasLength(1));
    final copied = (clipboardCalls.single.arguments as Map)['text'] as String;
    expect(copied, kInstallShareUrl);

    for (final forbidden in const [
      'Zainab-Sentinel-9x',
      'Alex',
      'Sam',
      'child-1',
      'family', 'fam-1',
      'qa@osratech.com',
      '482913',
      '482 · 913',
      'Pixel 7a',
      'dev-1',
      'testserver',
      '/android',
      'jwt-token',
    ]) {
      expect(text.contains(forbidden), isFalse, reason: 'share text leaked $forbidden');
      expect(copied.contains(forbidden), isFalse, reason: 'clipboard leaked $forbidden');
    }
    await unmount(tester);
  });

  testWidgets('#1431 T8: leaving the screen while a share is pending causes no stale snackbar or exception',
      (tester) async {
    final api = buildApi();
    final pending = Completer<InstallLinkShareOutcome>();
    final sharer = _FakeInstallLinkSharer()..pending = pending;
    useTallSurface(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
        installLinkSharerProvider.overrideWithValue(sharer),
      ],
      child: localizedTestApp(
        _ShareHost(
          child: PairingQrScreen(
            childId: 'child-1',
            childName: 'Zainab-Sentinel-9x',
            onSkip: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openShareScreen')));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);

    await tapSend(tester);
    expect(sharer.calls, 1);

    // Leave the screen before the share future settles.
    Navigator.of(tester.element(find.byType(PairP05Screen))).pop();
    await flush(tester);
    expect(find.byType(PairP05Screen), findsNothing);

    pending.completeError(PlatformException(code: 'share_failed', message: 'synthetic'));
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(tester.takeException(), isNull,
        reason: 'a completed share must not throw after the screen is gone');
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing,
        reason: 'no stale fallback snackbar after leaving P-05');
    expect(clipboardCalls, isEmpty,
        reason: 'a share finishing after dispose must not copy in the background');
    await unmount(tester);
  });

  testWidgets('#1431 T12: iOS copyToPasteboard completion (presented) adds no copy or snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..outcome = InstallLinkShareOutcome.presented;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(sharer.shared.single, '${l.pairP05InstallShareText}\n$kInstallShareUrl');
    expect(clipboardCalls, isEmpty,
        reason: 'copyToPasteboard completion must not also copy in Dart');
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);
    await unmount(tester);
  });

  testWidgets('#1431 T3b: ambiguous sharing result leaves clipboard untouched and shows no snackbar',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..outcome = InstallLinkShareOutcome.ambiguous;
    await pumpP05(tester, api, sharer);

    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(clipboardCalls, isEmpty, reason: 'ambiguous result must not copy');
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  testWidgets('#1431 T9: failed clipboard write resets the button, shows no false copied snackbar, and next tap can share',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()
      ..outcome = InstallLinkShareOutcome.unavailable;
    await pumpP05(tester, api, sharer);

    failNextClipboardSet = true;
    await tapSend(tester);
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(sharer.calls, 1);
    expect(clipboardCalls, hasLength(1));
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing,
        reason: 'no copied confirmation after a failed clipboard write');
    expect(tester.takeException(), isNull);
    expect(sendButton(tester).onPressed, isNotNull,
        reason: 'busy guard must reset after a failed clipboard write');

    sharer.outcome = InstallLinkShareOutcome.presented;
    await tapSend(tester);
    await flush(tester);
    expect(sharer.calls, 2, reason: 'next tap must be able to share again');
    expect(clipboardCalls, hasLength(1));
    await unmount(tester);
  });

  testWidgets('#1431 T10: share finishing while P-05 is mounted under another route does no background copy or stale snackbar',
      (tester) async {
    final api = buildApi();
    final pending = Completer<InstallLinkShareOutcome>();
    final sharer = _FakeInstallLinkSharer()..pending = pending;
    useTallSurface(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
        installLinkSharerProvider.overrideWithValue(sharer),
      ],
      child: localizedTestApp(
        _ShareHost(
          child: PairingQrScreen(
            childId: 'child-1',
            childName: 'Zainab-Sentinel-9x',
            onSkip: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openShareScreen')));
    await flush(tester);
    await tapSend(tester);
    expect(sharer.calls, 1);

    // Cover P-05 with another route; P-05 stays mounted underneath.
    Navigator.of(tester.element(find.byType(PairP05Screen))).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Covering route')),
      ),
    );
    await flush(tester);
    expect(find.text('Covering route'), findsOneWidget);

    pending.completeError(PlatformException(code: 'share_failed'));
    await flush(tester);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(clipboardCalls, isEmpty,
        reason: 'no background copy while P-05 is covered');
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing);
    expect(tester.takeException(), isNull);

    Navigator.of(tester.element(find.text('Covering route'))).pop();
    await flush(tester);
    expect(find.byType(PairP05Screen), findsOneWidget);
    expect(find.text(l.pairP05InstallLinkCopied), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull,
        reason: 'busy guard must release once the share Future settles');
    await unmount(tester);
  });

  testWidgets('#1431 T11: fast second tap immediately after launch sends no duplicate; guard releases on return',
      (tester) async {
    final api = buildApi();
    final launch = Completer<InstallLinkShareOutcome>();
    final sharer = _FakeInstallLinkSharer()..pending = launch;
    await pumpP05(tester, api, sharer);
    final button = find.byKey(const ValueKey('p05SendInstallLinkButton'));
    await tester.ensureVisible(button);
    await tester.pump();

    await tester.tap(button);
    await tester.tap(button, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 1));
    expect(sharer.calls, 1,
        reason: 'chooser launch handoff must hold the guard against a fast second tap');
    expect(sendButton(tester).onPressed, isNull);

    launch.complete(InstallLinkShareOutcome.presented);
    await flush(tester);
    expect(sendButton(tester).onPressed, isNotNull,
        reason: 'user return releases the guard without needing a delivery signal');
    expect(clipboardCalls, isEmpty);
    await unmount(tester);
  });

  testWidgets('#1431 T13: cancel, resize to landscape and reopen pass current button rect',
      (tester) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer()..outcome = InstallLinkShareOutcome.cancelled;
    addTearDown(tester.view.reset);
    const portraitView = Size(390, 844);
    const landscapeView = Size(844, 390);
    await setView(tester, portraitView);
    await tester.pumpWidget(buildP05(api: api, sharer: sharer));
    await flush(tester);
    expect(find.byType(PairP05Screen), findsOneWidget);

    final portraitRect = await scrollSendIntoView(tester);
    await tapSend(tester);
    expect(sharer.calls, 1);
    final portraitOrigin = sharer.origins.single;
    expectOriginOnButton(portraitOrigin, portraitRect, portraitView);
    expect(clipboardCalls, isEmpty);
    expect(sendButton(tester).onPressed, isNotNull);

    await setView(tester, landscapeView);
    await tester.pump();
    final landscapeRect = await scrollSendIntoView(tester);
    expect(landscapeRect, isNot(equals(portraitRect)));
    sharer.outcome = InstallLinkShareOutcome.presented;
    await tapSend(tester);
    expect(sharer.calls, 2);
    expect(sharer.origins.length, 2);
    final landscapeOrigin = sharer.origins[1];
    expectOriginOnButton(landscapeOrigin, landscapeRect, landscapeView);
    expect(clipboardCalls, isEmpty);

    // Negative controls must fail the real origin assertion.
    expect(() => expectOriginOnButton(portraitOrigin, landscapeRect, landscapeView),
        throwsA(isA<TestFailure>()));
    final shifted = landscapeRect.shift(const Offset(1.0, 0.0));
    expect(shifted.isEmpty, isFalse);
    expect(shifted.left, greaterThanOrEqualTo(0));
    expect(shifted.top, greaterThanOrEqualTo(0));
    expect(shifted.right, lessThanOrEqualTo(landscapeView.width));
    expect(shifted.bottom, lessThanOrEqualTo(landscapeView.height));
    expect(() => expectOriginOnButton(shifted, landscapeRect, landscapeView),
        throwsA(isA<TestFailure>()));
    await unmount(tester);
  });

  Future<void> runScaledOriginCase(
    WidgetTester tester, {
    required Locale locale,
    required TextDirection direction,
  }) async {
    final api = buildApi();
    final sharer = _FakeInstallLinkSharer();
    addTearDown(tester.view.reset);
    const view = Size(320, 844);
    await setView(tester, view);
    await tester.pumpWidget(buildP05(api: api, sharer: sharer, locale: locale, textScale: 2.0));
    await flush(tester);
    expect(find.byType(PairP05Screen), findsOneWidget);
    expect(tester.takeException(), isNull);

    final buttonRect = await scrollSendIntoView(tester);
    final buttonFinder = find.byKey(const ValueKey('p05SendInstallLinkButton'));
    final buttonContext = tester.element(buttonFinder);
    expect(MediaQuery.textScalerOf(buttonContext).scale(14.0), closeTo(28.0, 0.001));
    expect(Directionality.of(buttonContext), direction);
    final labelText = lookupAppLocalizations(locale).pairP05SendInstallLink;
    final labelFinder = find.descendant(
      of: buttonFinder,
      matching: find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == labelText,
      ),
    );
    expect(labelFinder, findsOneWidget);
    final labelParagraph = tester.renderObject<RenderParagraph>(labelFinder);
    expect(labelParagraph.textScaler.scale(14.0), closeTo(28.0, 0.001));
    expect(labelParagraph.textDirection, direction);
    expect(labelParagraph.didExceedMaxLines, isFalse,
        reason: 'button label must not exceed max lines');
    final labelRect = tester.getRect(labelFinder);
    expect(buttonRect.isEmpty, isFalse);
    expect(buttonRect.left, greaterThanOrEqualTo(0));
    expect(buttonRect.top, greaterThanOrEqualTo(0));
    expect(buttonRect.right, lessThanOrEqualTo(view.width));
    expect(buttonRect.bottom, lessThanOrEqualTo(view.height));
    expect(labelRect.left, greaterThanOrEqualTo(buttonRect.left));
    expect(labelRect.top, greaterThanOrEqualTo(buttonRect.top));
    expect(labelRect.right, lessThanOrEqualTo(buttonRect.right));
    expect(labelRect.bottom, lessThanOrEqualTo(buttonRect.bottom));
    expect(tester.takeException(), isNull);

    await tapSend(tester);
    expect(tester.takeException(), isNull);
    expect(sharer.calls, 1);
    expectOriginOnButton(sharer.origins.single, buttonRect, view);
    expect(clipboardCalls, isEmpty);
    await unmount(tester);
  }

  testWidgets('#1431 T14: 320 px / 200% text EN LTR scaling, direction, label and origin',
      (tester) async {
    await runScaledOriginCase(
      tester,
      locale: const Locale('en'),
      direction: TextDirection.ltr,
    );
  });

  testWidgets('#1431 T15: 320 px / 200% text AR RTL scaling, direction, label and origin',
      (tester) async {
    await runScaledOriginCase(
      tester,
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
    );
  });

  test('#1431 channel: PlatformInstallLinkSharer maps outcomes and passes origin', () async {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(kInstallLinkShareChannel);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var answer = 'presented';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return answer;
    });
    const sharer = PlatformInstallLinkSharer();
    final origin = const Rect.fromLTWH(12, 34, 56, 78);
    expect(await sharer.share('hello', origin: origin),
        InstallLinkShareOutcome.presented);
    expect(calls.single.method, 'shareText');
    expect(calls.single.arguments, {
      'text': 'hello',
      'origin': {'left': 12.0, 'top': 34.0, 'width': 56.0, 'height': 78.0},
    });
    for (final entry in {
      'cancelled': InstallLinkShareOutcome.cancelled,
      'ambiguous': InstallLinkShareOutcome.ambiguous,
      'unavailable': InstallLinkShareOutcome.unavailable,
      'failed': InstallLinkShareOutcome.failed,
      'unexpected': InstallLinkShareOutcome.ambiguous,
    }.entries) {
      answer = entry.key;
      expect(await sharer.share('hello'), entry.value, reason: entry.key);
    }
  });
  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets(
        '#1431 T16 semantics ${locale.languageCode}: unique localized Send install link node, enabled+tap before/after cancel, disabled+no tap while pending, one share call',
        (tester) async {
      final api = buildApi();
      final pending = Completer<InstallLinkShareOutcome>();
      final sharer = _FakeInstallLinkSharer()..pending = pending;
      await pumpP05(tester, api, sharer, locale: locale);
      final handle = tester.ensureSemantics();
      try {
        final l = lookupAppLocalizations(locale);
        final label = l.pairP05SendInstallLink;

        SemanticsData onlyButton(String tag) {
          final node = uniqueButtonNode(label, tag);
          expectShareControlAndEnclosingClean(node, tag);
          return node.getSemanticsData();
        }

        var node = onlyButton('before');
        expect(node.flagsCollection.isButton, isTrue,
            reason: 'before: exposed node must be a button');
        expect(node.flagsCollection.isEnabled, ui.Tristate.isTrue,
            reason: 'before: enabled flag must be true');
        expect(node.hasAction(SemanticsAction.tap), isTrue,
            reason: 'before: tap action must be present');

        await tapSend(tester);
        expect(sharer.calls, 1, reason: 'before: one share call');

        node = onlyButton('pending');
        expect(node.flagsCollection.isEnabled, ui.Tristate.isFalse,
            reason: 'pending: enabled flag must be false');
        expect(node.hasAction(SemanticsAction.tap), isFalse,
            reason: 'pending: tap action must be absent');
        await tester.tap(
          find.byKey(const ValueKey('p05SendInstallLinkButton')),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(sharer.calls, 1, reason: 'pending: guard prevents a duplicate share');

        pending.complete(InstallLinkShareOutcome.cancelled);
        await flush(tester);

        node = onlyButton('afterCancel');
        expect(node.flagsCollection.isEnabled, ui.Tristate.isTrue,
            reason: 'afterCancel: enabled flag must be restored');
        expect(node.hasAction(SemanticsAction.tap), isTrue,
            reason: 'afterCancel: tap action must be restored');
        expect(sharer.calls, 1, reason: 'only one fake share call in the whole flow');
        await unmount(tester);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        '#1431 T17 fallback semantics ${locale.languageCode}: unavailable share copies URL and exposes the localized copied confirmation as a live region',
        (tester) async {
      final api = buildApi();
      final sharer = _FakeInstallLinkSharer()
        ..outcome = InstallLinkShareOutcome.unavailable;
      await pumpP05(tester, api, sharer, locale: locale);
      final handle = tester.ensureSemantics();
      try {
        final l = lookupAppLocalizations(locale);
        await tapSend(tester);
        await flush(tester);

        expect(sharer.calls, 1);
        expect(clipboardCalls, hasLength(1));
        expect(clipboardCalls.single.method, 'Clipboard.setData');
        expect((clipboardCalls.single.arguments as Map)['text'], kInstallShareUrl);

        final nodes = collectExposedSemantics();
        final confirmations = nodes
            .where((d) => d.label == l.pairP05InstallLinkCopied)
            .toList();
        expect(confirmations, hasLength(1),
            reason: 'copied confirmation must be exposed once in semantics');
        final live = confirmations.single;
        expect(live.flagsCollection.isLiveRegion, isTrue,
            reason: 'copied confirmation must be exposed as a live region');
        expect(live.hint, isEmpty);
        expect(live.value, isEmpty);
        expectNoDetails(live, 'fallback');

        final fallbackButtonNode =
            uniqueButtonNode(l.pairP05SendInstallLink, 'fallback');
        expectShareControlAndEnclosingClean(fallbackButtonNode, 'fallback');
        final fallbackButton = fallbackButtonNode.getSemanticsData();
        expect(fallbackButton.flagsCollection.isEnabled, ui.Tristate.isTrue,
            reason: 'fallback: button enabled again after copy fallback');
        expect(fallbackButton.hasAction(SemanticsAction.tap), isTrue,
            reason: 'fallback: tap action restored after copy fallback');
        await unmount(tester);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        '#1431 T18 fallback semantics ${locale.languageCode}: failed clipboard write leaves no false confirmation or live region',
        (tester) async {
      final api = buildApi();
      final sharer = _FakeInstallLinkSharer()
        ..outcome = InstallLinkShareOutcome.unavailable;
      await pumpP05(tester, api, sharer, locale: locale);
      final handle = tester.ensureSemantics();
      try {
        final l = lookupAppLocalizations(locale);
        failNextClipboardSet = true;
        await tapSend(tester);
        await flush(tester);

        expect(sharer.calls, 1);
        expect(clipboardCalls, hasLength(1));
        final nodes = collectExposedSemantics();
        final falseConfirmations = nodes
            .where((d) => nodeExposesText(d, l.pairP05InstallLinkCopied))
            .toList();
        expect(
          falseConfirmations,
          isEmpty,
          reason:
              'failed copy must not expose a false confirmation across label, hint or value '
              '(${falseConfirmations.map(describeExposed).toList()})',
        );
        final falseLiveConfirmations = nodes
            .where((d) =>
                d.flagsCollection.isLiveRegion &&
                nodeExposesText(d, l.pairP05InstallLinkCopied))
            .toList();
        expect(
          falseLiveConfirmations,
          isEmpty,
          reason:
              'failed copy must not expose a live-region confirmation across label, hint or value '
              '(${falseLiveConfirmations.map(describeExposed).toList()})',
        );
        final failedCopyButtonNode =
            uniqueButtonNode(l.pairP05SendInstallLink, 'failedCopy');
        expectShareControlAndEnclosingClean(
            failedCopyButtonNode, 'failedCopy');
        final failedCopyButton = failedCopyButtonNode.getSemanticsData();
        expect(failedCopyButton.flagsCollection.isEnabled, ui.Tristate.isTrue,
            reason: 'failed copy: button enabled again');
        expect(failedCopyButton.hasAction(SemanticsAction.tap), isTrue,
            reason: 'failed copy: tap action restored');
        expect(tester.takeException(), isNull);
        await unmount(tester);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        '#1431 T19 semantics ${locale.languageCode}: enclosing check accepts an unrelated sibling with a legitimate hint and ordinary labels elsewhere on screen',
        (tester) async {
      final api = buildApi();
      final sharer = _FakeInstallLinkSharer();
      useTallSurface(tester);
      final screen = PairingQrScreen(
        childId: 'child-1',
        childName: 'Zainab-Sentinel-9x',
        onSkip: () {},
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p05PairEnabledProvider.overrideWithValue(true),
          installLinkSharerProvider.overrideWithValue(sharer),
        ],
        child: localizedTestApp(
          Column(
            children: [
              Expanded(child: screen),
              Semantics(
                container: true,
                hint: 'Opens the help page',
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Help'),
                ),
              ),
            ],
          ),
          locale: locale,
        ),
      ));
      await flush(tester);
      expect(find.byType(PairP05Screen), findsOneWidget);
      final handle = tester.ensureSemantics();
      try {
        final l = lookupAppLocalizations(locale);
        final all = collectExposedSemantics();
        expect(
          all.where((d) => d.hint == 'Opens the help page'),
          hasLength(1),
          reason: 'the clean case needs a real sibling hit in the exposed tree',
        );
        expect(
          all.where((d) => d.label.contains('Zainab-Sentinel-9x')),
          isNotEmpty,
          reason: 'ordinary visible labels elsewhere on screen remain exposed',
        );
        final buttonNode =
            uniqueButtonNode(l.pairP05SendInstallLink, 'siblingClean');
        expectShareControlAndEnclosingClean(buttonNode, 'siblingClean');
        expect(tester.takeException(), isNull);
        await unmount(tester);
      } finally {
        handle.dispose();
      }
    });
  }

}

class _FakeInstallLinkSharer implements InstallLinkSharer {
  int calls = 0;
  final List<String> shared = <String>[];
  final List<Rect?> origins = <Rect?>[];
  InstallLinkShareOutcome outcome = InstallLinkShareOutcome.presented;
  Object? error;
  Completer<InstallLinkShareOutcome>? pending;

  @override
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin}) {
    calls += 1;
    shared.add(text);
    origins.add(origin);
    final p = pending;
    if (p != null) return p.future;
    final e = error;
    if (e != null) return Future.error(e);
    return Future.value(outcome);
  }
}

class _ShareHost extends StatelessWidget {
  const _ShareHost({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const ValueKey('openShareScreen'),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => child),
          ),
          child: const Text('Open P-05'),
        ),
      ),
    );
  }
}

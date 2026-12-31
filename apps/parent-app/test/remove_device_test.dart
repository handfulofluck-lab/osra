import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart' show shouldRefreshOn401;
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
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

  testWidgets('in the 24 hours after a completed reset it says from when it works, and keeps the device', (tester) async {
    await _pump(
      tester,
      deleteHandler: (_) => const FakeHttpError(409, {'error': 'recent_two_step_reset', 'retryAt': '2026-12-29T10:30:00.000Z'}),
    );

    await _openConfirmation(tester);
    await tester.enterText(find.byKey(const ValueKey('removeDevicePasswordField')), 'SomePass!');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Two-step verification was reset on your account.'), findsOneWidget);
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

    // #1687 (UI/UX Bureau 7630200786): a view-only parent has the menu for "About this device" only;
    // it never offers Remove or Rename, enabled or disabled.
    final menu = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
    expect(menu, findsOneWidget);
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('removeDeviceMenuItem-dev-1')), findsNothing);
    expect(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')), findsNothing);
    expect(find.text('Remove device'), findsNothing);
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

    // #1687 (UI/UX Bureau 7630200786): a view-only parent has the menu for "About this device" only;
    // it never offers Remove or Rename, enabled or disabled.
    final menu = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
    expect(menu, findsOneWidget);
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('aboutDeviceMenuItem-dev-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('removeDeviceMenuItem-dev-1')), findsNothing);
    expect(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')), findsNothing);
    expect(find.text('Remove device'), findsNothing);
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
    await tester.ensureVisible(find.text('إلغاء'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();

    expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  // Mutant (#1446 UI/UX Bureau 7415319383 item 1): dropping the <360 dp or >=2.0x text-scale
  // threshold breaks compact full-screen selection or turns large screens into full-screen pages.
  test('shouldUseFullScreenRemoveDevice switches to full-screen below 360 dp or at 2.0x+ text scale', () {
    expect(shouldUseFullScreenRemoveDevice(const Size(390, 844), const TextScaler.linear(1.0)), isFalse);
    expect(shouldUseFullScreenRemoveDevice(const Size(360, 800), const TextScaler.linear(1.9)), isFalse);
    expect(shouldUseFullScreenRemoveDevice(const Size(359, 800), const TextScaler.linear(1.0)), isTrue);
    expect(shouldUseFullScreenRemoveDevice(const Size(390, 844), const TextScaler.linear(2.0)), isTrue);
    expect(shouldUseFullScreenRemoveDevice(const Size(320, 568), const TextScaler.linear(3.1)), isTrue);
  });

  // Mutant (#1446 UI/UX Bureau 7415319383 items 1-5):
  // - Keeping AlertDialog at 320x568 @ 3.1x breaks full-screen assertion and hides inputs/actions.
  // - Keeping fixed actions bar or omitting scroll/keyboard insets prevents reaching Submit with keyboard up.
  // - Losing focus or placing inline error below the wrong field breaks inline error & focus assertions.
  // - Breaking "Remove" mid-word or clipping the title fails the word-boundary TextPainter check.
  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets(
      'compact 320x568 scale=3.1 full-screen page scrolls to both fields, keeps focus on wrong proof, and submits with keyboard up (${locale.languageCode})',
      (tester) async {
        var attempts = 0;
        late _RemoveDeviceFixture fixture;
        fixture = await _pump(
          tester,
          locale: locale,
          size: const Size(320, 568),
          textScale: 3.1,
          mfaEnabled: true,
          deleteHandler: (req) {
            attempts++;
            if (attempts == 1) {
              return const FakeHttpError(401, {'error': 'reauth_failed'});
            }
            return fixture._delete(req);
          },
        );

        expect(find.byKey(const ValueKey('deviceActionsMenu-dev-1')), findsOneWidget);
        expect(find.text('55%'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
        await tester.pumpAndSettle();
        // #1687: with a third entry the menu is taller than this 320x568 screen at 3.1x text, so the
        // parent scrolls the menu to reach Remove.
        final removeEntry = find.text(locale.languageCode == 'ar' ? 'إزالة الجهاز' : 'Remove device');
        await tester.ensureVisible(removeEntry);
        await tester.pumpAndSettle();
        await tester.tap(removeEntry);
        await tester.pumpAndSettle();

        // Item 1: full-screen page on compact viewport, not AlertDialog.
        expect(find.byKey(const ValueKey('removeDeviceFullScreen')), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const ValueKey('removeDeviceScrollView')), findsOneWidget);

        // Item 2: title wraps at word boundaries over <= 3 lines, never clips, never breaks mid-word.
        final titleFinder = find.byKey(const ValueKey('removeDeviceConfirmTitle'));
        expect(titleFinder, findsOneWidget);
        final titleWidget = tester.widget<Text>(titleFinder);
        final titleBox = tester.renderObject<RenderBox>(titleFinder);
        expect(titleWidget.maxLines, lessThanOrEqualTo(3));
        expect(titleWidget.overflow, TextOverflow.visible);
        final titleWords = (titleWidget.data ?? '').split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
        for (final word in titleWords) {
          final tp = TextPainter(
            text: TextSpan(text: word, style: titleWidget.style),
            textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            textScaler: const TextScaler.linear(3.1),
            maxLines: 1,
          )..layout();
          expect(
            tp.width,
            lessThanOrEqualTo(titleBox.size.width + 0.5),
            reason: 'word "$word" would break mid-word inside ${titleBox.size.width} dp',
          );
        }

        // Item 3 + 4 + 5: simulate software keyboard up, scroll to both fields, submit wrong proof,
        // confirm inline error renders directly under the failing field and that field keeps focus.
        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        addTearDown(() => tester.view.resetViewInsets());
        await tester.pumpAndSettle();

        final passwordFinder = find.byKey(const ValueKey('removeDevicePasswordField'));
        final codeFinder = find.byKey(const ValueKey('removeDeviceCodeField'));
        final submitFinder = find.byKey(const ValueKey('removeDeviceConfirmButton'));

        await tester.ensureVisible(passwordFinder);
        await tester.pumpAndSettle();
        await tester.enterText(passwordFinder, 'WrongPass!');
        await tester.pump();

        await tester.ensureVisible(codeFinder);
        await tester.pumpAndSettle();
        await tester.tap(codeFinder);
        await tester.pump();
        await tester.enterText(codeFinder, '000000');
        await tester.pump();

        await tester.ensureVisible(submitFinder);
        await tester.pumpAndSettle();
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        // Inline error appears directly below the code field, the code field retains focus,
        // and the focused field stays inside the visible viewport above viewInsets.bottom (220).
        final errorFinder = find.byKey(const ValueKey('removeDeviceError'));
        expect(errorFinder, findsOneWidget);
        final codeRect = tester.getRect(codeFinder);
        final errorRect = tester.getRect(errorFinder);
        const visibleBottom = 568.0 - 220.0;
        expect(codeRect.top, greaterThanOrEqualTo(0.0));
        expect(codeRect.bottom, lessThanOrEqualTo(visibleBottom));
        expect(errorRect.top, greaterThanOrEqualTo(codeRect.bottom - 1.0));
        expect(errorRect.top, lessThan(visibleBottom));
        final codeField = tester.widget<TextField>(codeFinder);
        expect(codeField.focusNode?.hasFocus, isTrue);

        // Retry with corrected proof while keyboard stays up and reach Submit inside the scroll.
        await tester.ensureVisible(codeFinder);
        await tester.pumpAndSettle();
        await tester.enterText(codeFinder, '123456');
        await tester.pump();
        expect(find.byKey(const ValueKey('removeDeviceError')), findsNothing);

        await tester.ensureVisible(submitFinder);
        await tester.pumpAndSettle();
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        expect(fixture.api.calls('DELETE', '/v1/devices/dev-1'), hasLength(2));
        expect(find.text('Pixel 7a'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // #2521: Remove device labels the field "OSRA account password" with helper "Not the parent PIN."
  // and drops the helper while a refused-password error stands. Mutant: revert to passwordLabel or keep helperText on error.
  testWidgets('#2521 shows account password label above dialog field and hides helper on wrong password',
      (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    await _pump(
      tester,
      deleteHandler: (_) => const FakeHttpError(401, {'error': 'reauth_failed'}),
    );
    await _openConfirmation(tester);
    final fieldFinder = find.byKey(const ValueKey('removeDevicePasswordField'));
    expect(tester.widget<TextField>(fieldFinder).decoration?.labelText, isNull,
        reason: 'label stands above the field inside AlertDialog so narrow dialogs never shorten it');
    expect(find.text(en.accountPasswordLabel), findsOneWidget);
    expect(find.text(en.passwordLabel), findsNothing);
    expect(find.text(en.accountPasswordNotPin), findsOneWidget);

    await tester.enterText(fieldFinder, 'WrongPass!');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('removeDeviceConfirmButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('removeDeviceError')), findsOneWidget);
    expect(find.text(en.accountPasswordNotPin), findsNothing,
        reason: 'helper line must be hidden while the refused-password error stands');

    // Clear error by typing -> helper line returns.
    await tester.enterText(fieldFinder, 'NextPass!');
    await tester.pump();
    expect(find.byKey(const ValueKey('removeDeviceError')), findsNothing);
    expect(find.text(en.accountPasswordNotPin), findsOneWidget);
  });

  for (final (locale, size, textScale, expectDialog) in const [
    (Locale('fr'), Size(390, 844), 1.0, true),
    (Locale('en'), Size(320, 568), 2.0, false),
    (Locale('ar'), Size(320, 568), 2.0, false),
  ]) {
    testWidgets(
      '#2521 account password label and helper fit (${locale.languageCode} ${size.width.toInt()}/${(textScale * 100).toInt()}%)',
      (tester) async {
        final l10n = lookupAppLocalizations(locale);
        await _pump(tester, locale: locale, size: size, textScale: textScale);
        final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
        await tester.ensureVisible(menuFinder);
        await tester.pumpAndSettle();
        await tester.tap(menuFinder);
        await tester.pumpAndSettle();
        final removeEntry = find.text(l10n.removeDevice);
        await tester.ensureVisible(removeEntry);
        await tester.pumpAndSettle();
        await tester.tap(removeEntry);
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(const ValueKey('removeDevicePasswordField'));
        expect(fieldFinder, findsOneWidget);
        if (expectDialog) {
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(tester.widget<TextField>(fieldFinder).decoration?.labelText, isNull);
          expect(
            tester.getRect(find.text(l10n.accountPasswordLabel)).bottom,
            lessThanOrEqualTo(tester.getRect(fieldFinder).top),
          );
        } else {
          expect(find.byKey(const ValueKey('removeDeviceFullScreen')), findsOneWidget);
        }
        expect(find.text(l10n.accountPasswordLabel), findsOneWidget);
        expect(find.text(l10n.passwordLabel), findsNothing);
        expect(find.text(l10n.accountPasswordNotPin), findsOneWidget);
        expect(tester.takeException(), isNull,
            reason: 'no overflow (${locale.languageCode} ${size.width.toInt()}/${(textScale * 100).toInt()}%)');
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

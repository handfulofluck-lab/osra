import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/core/limit_duration.dart';
import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_fr.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// Focused French daily-limit terminology and narrow-width wrap regression (#1148).
///
/// Mutants that break this suite:
/// - Reverting any of the 5 aligned keys (`insightsDailyBudgetLabel`,
///   `insightsNoDailyLimit`, `insightsTrendLimitLine`, `dailyLimitDuration`,
///   `weekendLimitDuration`) to `journalière`/`journalier` or `:` fails the
///   literal expectations.
/// - Reintroducing ` :` or `\u00A0:` before `{duration}` in `dailyLimitDuration`
///   fails the 320 px / 200% `AppPicker` `leadingColon == false` and
///   `longestTokenWidth < boxMaxWidth` assertions (163.4 px > 160.0 px).
///
/// Note on 320 px / 200% `AppPicker`: the disabled subtitle wraps to 5 lines
/// (`Limite / quotidienne / de 6 heures / et 10 / minutes`) inside the 160 px
/// `ListTile.subtitle` box with 10.8 px horizontal headroom on `quotidienne`,
/// leaving the checkbox and Confirm button unclipped.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final wordChar = RegExp(r'[A-Za-zÀ-ÖØ-öø-ÿ0-9]');

  ({
    List<String> lines,
    bool leadingColon,
    bool midWordBreak,
    bool didExceedMaxLines,
    double longestTokenWidth,
    double boxMaxWidth,
  }) inspectParagraph(
    WidgetTester tester,
    Finder textFinder, {
    required String tag,
    required bool expect200,
  }) {
    expect(textFinder, findsOneWidget, reason: '$tag: text widget not found');
    final richFinder = find.descendant(
      of: textFinder,
      matching: find.byType(RichText),
    );
    expect(richFinder, findsOneWidget, reason: '$tag: expected single RichText');
    final rp = tester.renderObject<RenderParagraph>(richFinder);
    final scaled16 = rp.textScaler.scale(16);
    expect(
      scaled16,
      expect200 ? 32.0 : 16.0,
      reason: '$tag: rendered textScaler must match ${expect200 ? "200%" : "100%"}',
    );
    final plain = rp.text.toPlainText();
    final tp = TextPainter(
      text: rp.text,
      textDirection: rp.textDirection,
      textScaler: rp.textScaler,
      textAlign: rp.textAlign,
      maxLines: rp.maxLines,
      locale: rp.locale,
      strutStyle: rp.strutStyle,
      textWidthBasis: rp.textWidthBasis,
      textHeightBehavior: rp.textHeightBehavior,
    )..layout(minWidth: rp.constraints.minWidth, maxWidth: rp.constraints.maxWidth);
    final lines = <String>[];
    var offset = 0;
    while (offset < plain.length) {
      final range = tp.getLineBoundary(TextPosition(offset: offset));
      if (range.end <= offset) break;
      lines.add(plain.substring(range.start, range.end));
      offset = range.end;
    }
    tp.dispose();

    var longestTokenWidth = 0.0;
    for (final tok in plain.split(' ')) {
      if (tok.isEmpty) continue;
      final t = TextPainter(
        text: TextSpan(text: tok, style: rp.text.style),
        textDirection: rp.textDirection,
        textScaler: rp.textScaler,
        locale: rp.locale,
      )..layout();
      if (t.width > longestTokenWidth) {
        longestTokenWidth = t.width;
      }
      t.dispose();
    }

    var leadingColon = false;
    var midWordBreak = false;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trimLeft().startsWith(':')) {
        leadingColon = true;
      }
      if (i + 1 < lines.length && lines[i].isNotEmpty && lines[i + 1].isNotEmpty) {
        final left = lines[i][lines[i].length - 1];
        final right = lines[i + 1][0];
        if (wordChar.hasMatch(left) && wordChar.hasMatch(right)) {
          midWordBreak = true;
        }
      }
    }
    return (
      lines: lines,
      leadingColon: leadingColon,
      midWordBreak: midWordBreak,
      didExceedMaxLines: rp.didExceedMaxLines,
      longestTokenWidth: longestTokenWidth,
      boxMaxWidth: rp.constraints.maxWidth,
    );
  }

  test('French daily-limit terminology uses quotidien/quotidienne and Option D phrasing (#1148)', () {
    final AppLocalizations fr = AppLocalizationsFr();
    expect(
      fr.dailyLimitDuration(formatLimitDuration(fr, 1)),
      'Limite quotidienne de 1 minute',
    );
    expect(
      fr.dailyLimitDuration(formatLimitDuration(fr, 60)),
      'Limite quotidienne de 1 heure',
    );
    expect(
      fr.dailyLimitDuration(formatLimitDuration(fr, 61)),
      'Limite quotidienne de 1 heure et 1 minute',
    );
    expect(
      fr.dailyLimitDuration(formatLimitDuration(fr, 370)),
      'Limite quotidienne de 6 heures et 10 minutes',
    );
    expect(
      fr.weekendLimitDuration(formatLimitDuration(fr, 370)),
      'Limite week-end de 6 heures et 10 minutes',
    );
    expect(fr.insightsNoDailyLimit, 'Pas de limite quotidienne');
    expect(fr.insightsTrendLimitLine, 'Limite quotidienne');
  });

  for (final narrow in const [false, true]) {
    final sizeTag = narrow ? '320-200' : '390-100';
    testWidgets('AppPicker FR disabled 370 min wraps without leading colon or clipping ($sizeTag)', (tester) async {
      final viewportWidth = narrow ? 320.0 : 390.0;
      final viewportHeight = narrow ? 1000.0 : 844.0;
      tester.view.physicalSize = Size(viewportWidth, viewportHeight);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2.0 : 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/apps': (_) => {
              'apps': [
                {
                  'packageId': 'com.example.longlearningapp',
                  'label': 'Académie Interactive de Mathématiques et Sciences Pour Enfants',
                  'isSystem': false,
                },
                {
                  'packageId': 'com.example.other',
                  'label': 'Lecteur de livres',
                  'isSystem': false,
                },
              ],
              'truncated': false,
            },
      });
      final fr = AppLocalizationsFr();
      final disabledReason = fr.dailyLimitDuration(formatLimitDuration(fr, 370));
      expect(disabledReason, 'Limite quotidienne de 6 heures et 10 minutes');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: AppPicker(
                childId: 'child-1',
                childName: 'Alex',
                disabled: {'com.example.longlearningapp': disabledReason},
              ),
            ),
            locale: const Locale('fr'),
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: ThemeMode.light,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await maybeCaptureFrame(tester, 'app-picker-fr-370-$sizeTag.png');

      final subWrap = inspectParagraph(
        tester,
        find.text(disabledReason),
        tag: 'app-picker-370-$sizeTag',
        expect200: narrow,
      );
      final checkFinder = find.byKey(const ValueKey('appPickerCheck-com.example.longlearningapp'));
      final confirmFinder = find.byKey(const ValueKey('appPickerConfirm'));
      expect(checkFinder, findsOneWidget);
      expect(confirmFinder, findsOneWidget);
      for (final f in [find.text(disabledReason), checkFinder, confirmFinder]) {
        final rect = tester.getRect(f);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(viewportWidth));
      }
      expect(subWrap.didExceedMaxLines, isFalse);
      expect(subWrap.leadingColon, isFalse);
      expect(subWrap.midWordBreak, isFalse);
      expect(subWrap.longestTokenWidth, lessThan(subWrap.boxMaxWidth));
      if (narrow) {
        // Four lines at 320 px and 200%: the row gives its text more room at very large text (it was five).
        expect(subWrap.lines.length, 4);
      }
    });
  }

  for (final daily in const [1, 60, 61, 370]) {
    for (final narrow in const [false, true]) {
      final sizeTag = narrow ? '320-200' : '390-100';
      testWidgets('Rules Editor FR daily=$daily weekend=370 wraps cleanly ($sizeTag)', (tester) async {
        final viewportWidth = narrow ? 320.0 : 390.0;
        final viewportHeight = narrow ? 1800.0 : 1200.0;
        tester.view.physicalSize = Size(viewportWidth, viewportHeight);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2.0 : 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        final payload = ruleSetPayload('child-1');
        payload['screenTime'] = {
          ...Map<String, dynamic>.from(payload['screenTime'] as Map),
          'dailyLimitMinutes': daily,
          'weekendLimitMinutes': 370,
          'schoolHours': {
            'start': '08:00',
            'end': '15:00',
            'days': [1, 2, 3, 4, 5],
          },
        };
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/rules/child-1': (_) => payload,
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              clockProvider.overrideWithValue(() => DateTime(2026, 12, 11, 14)),
            ],
            child: localizedTestApp(
              const RepaintBoundary(
                key: ValueKey('frameRoot'),
                child: RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.limits),
              ),
              locale: const Locale('fr'),
              theme: withFrameFonts(AppTheme.light),
              darkTheme: withFrameFonts(AppTheme.dark),
              themeMode: ThemeMode.light,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final fr = AppLocalizationsFr();
        final expectedDaily = fr.dailyLimitDuration(formatLimitDuration(fr, daily));
        final expectedWeekend = fr.weekendLimitDuration(formatLimitDuration(fr, 370));
        expect(expectedDaily, startsWith('Limite quotidienne de '));
        expect(expectedWeekend, startsWith('Limite week-end de '));

        if (narrow && (daily == 61 || daily == 370)) {
          await maybeCaptureFrame(tester, 'rules-editor-fr-d$daily-w370-$sizeTag.png');
        }

        final dailyWrap = inspectParagraph(
          tester,
          find.text(expectedDaily),
          tag: 'rules-daily-$daily-$sizeTag',
          expect200: narrow,
        );
        final weekendWrap = inspectParagraph(
          tester,
          find.text(expectedWeekend),
          tag: 'rules-weekend-370-with-d$daily-$sizeTag',
          expect200: narrow,
        );

        final todayChip = find.byKey(const ValueKey('screenTimeTodayChip'));
        final dailySwitch = find.byKey(const ValueKey('screenTimeNoLimit-daily'));
        final weekendSwitch = find.byKey(const ValueKey('screenTimeNoLimit-weekend'));
        expect(todayChip, findsOneWidget);
        expect(dailySwitch, findsOneWidget);
        expect(weekendSwitch, findsOneWidget);
        expect(find.byType(Slider), findsNWidgets(2));

        for (final f in [find.text(expectedDaily), find.text(expectedWeekend), todayChip, dailySwitch, weekendSwitch]) {
          final rect = tester.getRect(f);
          expect(rect.left, greaterThanOrEqualTo(0), reason: 'left clipped for $f');
          expect(rect.right, lessThanOrEqualTo(viewportWidth), reason: 'right clipped for $f');
          expect(rect.height, greaterThan(0), reason: 'zero height for $f');
        }

        expect(dailyWrap.didExceedMaxLines, isFalse);
        expect(dailyWrap.midWordBreak, isFalse);
        expect(dailyWrap.leadingColon, isFalse);
        expect(dailyWrap.longestTokenWidth, lessThan(dailyWrap.boxMaxWidth));
        expect(weekendWrap.didExceedMaxLines, isFalse);
        expect(weekendWrap.midWordBreak, isFalse);
        expect(weekendWrap.leadingColon, isFalse);
        expect(weekendWrap.longestTokenWidth, lessThan(weekendWrap.boxMaxWidth));
      });
    }
  }
}

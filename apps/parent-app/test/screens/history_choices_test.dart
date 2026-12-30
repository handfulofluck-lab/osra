import 'package:familyshield_parent/features/reports/usage_history_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/fitting_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fake_api_client.dart';
import 'screen_harness.dart';
import 'text_fit.dart';

/// The choices on "Screen time and web" on a small phone with text at 200 %.
void main() {
  const page = ValueKey('page');

  for (final language in ['en', 'ar', 'tr', 'ur', 'id', 'ms', 'fr']) {
    testWidgets('days on one line and the whole name of the filter, $language', (tester) async {
      await tester.runAsync(loadGalleryFonts);
      tester.view.physicalSize = const Size(320, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final l10n = await AppLocalizations.delegate.load(Locale(language));

      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient({
            ...standardRoutes(),
            'GET /v1/reports/usage': (_) => {'childId': 'child-1', 'days': 7, 'totalMinutes': 0, 'series': const <Object>[]},
            'GET /v1/reports/web': (_) => {'childId': 'child-1', 'days': 7, 'items': const <Object>[]},
          })),
        ],
        child: MaterialApp(
          theme: galleryTheme(AppTheme.light, language),
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => LargeTextTheme(child: child!),
          home: const RepaintBoundary(key: page, child: UsageHistoryScreen(childId: 'child-1')),
        ),
      ));
      await tester.pumpAndSettle();

      for (final days in [7, 14, 30]) {
        final name = find.descendant(
          of: find.byKey(const ValueKey('usageWindowSelector')),
          matching: find.text(l10n.daysShort(days)),
        );
        final words = tester.renderObject<RenderParagraph>(
            find.descendant(of: name, matching: find.byType(RichText)));
        // Breaks when the choices lose width to their margins: the Arabic days take two lines then.
        expect(words.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(words.size.width), reason: '$days days');
      }

      final filter = find.byKey(const ValueKey('blockedOnlyFilter'));
      for (final chosen in [false, true]) {
        final widget = tester.widget(filter);
        expect(widget is SwitchListTile ? widget.value : (widget as FilterChip).selected, chosen);
        // Breaks when it is always a chip: the Turkish name is cut then, and with the check mark two more are.
        final cut = findCutText(tester.renderObject(find.byKey(page)), tester.view.physicalSize);
        expect(cut.where((c) => c.text == l10n.blockedOnly), isEmpty, reason: 'chosen: $chosen');
        await tester.tap(filter);
        await tester.pumpAndSettle();
      }
    });
  }
}

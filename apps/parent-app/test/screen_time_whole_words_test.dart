import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// UI/UX Bureau, 24 Dec 2026 (#2168): the Malay "persekolahan" broke inside the word beside the buttons.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('$locale: the names of the two limits keep their words whole at 320 px and 200 % text', (tester) async {
      tester.view.physicalSize = const Size(320, 4000);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes()))],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: withFrameFonts(AppTheme.light),
          home: const ScreenTimeScreen(childId: 'child-1'),
        ),
      ));
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(locale);
      for (final name in [l10n.stSchoolDays, l10n.stWeekend]) {
        final paragraph = tester.renderObject<RenderParagraph>(find.text(name));
        // The least width a text can have is that of its longest word.
        expect(paragraph.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(paragraph.constraints.maxWidth),
            reason: name);
      }
      expect(tester.takeException(), isNull);
    });
  }
}

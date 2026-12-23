import 'dart:io';

import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/settings/delete_account_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #620: the delete account screen while a store still bills the family, in every language, also on a 320 px
/// wide phone with 200% text. An overflow fails the row; with `OSRA_FRAME_DIR` set it also saves the picture.
void main() {
  setUpAll(() async {
    await loadFrameFonts();
    final arabic = File(r'C:\Windows\Fonts\tahoma.ttf');
    if (arabic.existsSync()) {
      final font = Future.value(ByteData.sublistView(arabic.readAsBytesSync()));
      await (FontLoader('NotoNaskhArabic')..addFont(font)).load();
    }
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(320, 1900), 2.0)]) {
      testWidgets('${locale.languageCode} at ${size.width.toInt()} px, text x$scale', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final client = FakeApiClient({
          ...standardRoutes(familyMe: familyMeTwoChildren()),
          'GET /v1/family/entitlement': (_) => {
                'status': 'active',
                'auto_renews': true,
                'manage_on': 'app_store',
                'store_account_id': 'a' * 32,
              },
        });
        await tester.pumpWidget(RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(client),
              planEnabledProvider.overrideWithValue(true),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: withFrameFonts(AppTheme.light),
              home: const DeleteAccountScreen(),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('deleteAccountStillBilled')), findsOneWidget);
        // Neither the address to type nor the hint under the field may be cut.
        final l10n = AppLocalizations.of(tester.element(find.byType(DeleteAccountScreen)));
        for (final text in [
          find.byKey(const ValueKey('deleteAccountTypeEmail')),
          find.text(l10n.deleteAccountTypeHint),
        ]) {
          final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText)));
          expect(paragraph.didExceedMaxLines, isFalse);
        }
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '${locale.languageCode}-${size.width.toInt()}.png');
      });
    }
  }
}

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/fitting_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screen_harness.dart';

/// The letters of a button stay inside it. Urdu letters rise above the line Flutter measures, so the check looks
/// at the drawn picture and not at the size of the text.
void main() {
  const frame = ValueKey('frame');

  for (final language in ['en', 'ar', 'tr', 'ur', 'id', 'ms', 'fr']) {
    testWidgets('no letter sticks out of a button, $language', (tester) async {
      await tester.runAsync(loadGalleryFonts);
      tester.view.physicalSize = const Size(320, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final l10n = await AppLocalizations.delegate.load(Locale(language));

      for (final scale in [1.0, 1.15, 1.29, 1.3, 1.5, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpWidget(MaterialApp(
          theme: galleryTheme(AppTheme.light, language),
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => LargeTextTheme(child: child!),
          home: RepaintBoundary(
            key: frame,
            child: ColoredBox(
              color: Colors.white,
              child: Center(
                child: FilledButton(
                  // Red letters on black, so that they are easy to find in the picture.
                  style: FilledButton.styleFrom(backgroundColor: Colors.black, foregroundColor: const Color(0xFFFF0000)),
                  onPressed: () {},
                  child: Text(l10n.retry),
                ),
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        final button = tester.getRect(find.descendant(of: find.byType(FilledButton), matching: find.byType(Material)));

        final picture = await tester.runAsync(() async {
          final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(frame)).toImage();
          return (await image.toByteData(format: ui.ImageByteFormat.rawRgba), image.width);
        });
        final (bytes, width) = picture!;
        var top = double.infinity;
        var bottom = 0.0;
        for (var i = 0; i < bytes!.lengthInBytes; i += 4) {
          if (bytes.getUint8(i) - bytes.getUint8(i + 1) < 100) continue;
          final y = (i ~/ 4 ~/ width).toDouble();
          top = math.min(top, y);
          bottom = math.max(bottom, y + 1);
        }
        expect(top, lessThan(bottom), reason: 'no letters found at $scale× text');
        // Breaks when Urdu buttons lose their extra room at large text: at 200 % the kaf stroke rises above the button.
        expect(top - button.top, greaterThanOrEqualTo(2), reason: 'above, at $scale× text');
        expect(button.bottom - bottom, greaterThanOrEqualTo(2), reason: 'below, at $scale× text');
      }
    });
  }
}

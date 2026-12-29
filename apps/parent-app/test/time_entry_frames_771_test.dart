import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/time_entry.dart';

import 'frame_capture.dart';

/// #1613 Bureau review frames: the time entry dialog in Arabic at 320 dp, 100% and 200% text, on a
/// 24-hour and a 12-hour clock. Set `OSRA_FRAME_DIR` to write the PNG files; without it the rows only
/// check that each state renders with both fields in hour:minute order.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  const variants = <(String, bool, double)>[
    ('24h-100', true, 1),
    ('24h-200', true, 2),
    ('12h-100', false, 1),
    ('12h-200', false, 2),
  ];
  for (final (label, use24, scale) in variants) {
    final name = 'time-entry-ar-320-$label.png';
    testWidgets('frame $name', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          theme: withFrameFonts(AppTheme.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              alwaysUse24HourFormat: use24,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showOsraTimeEntry(context, initial: const TimeOfDay(hour: 22, minute: 30)),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await maybeCaptureFrame(tester, name);
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      expect(tester.getCenter(fields.at(0)).dx, lessThan(tester.getCenter(fields.at(1)).dx),
          reason: 'hour stays left of minute in Arabic');
    });
  }
}

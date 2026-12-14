import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/widgets/time_entry.dart';

/// #1613: the entry a parent actually types with, in all three digit families and in both clocks.
///
/// Before this widget the typed path was Material's `TimePickerDialog`, which parses with `int.tryParse`
/// and therefore commits ASCII only — `٢٢:٣٠` left the dialog with no value (Codex, 7522370737). These
/// rows fail against that dialog and pass against ours.
void main() {
  Future<TimeOfDay?> open(
    WidgetTester tester, {
    required TimeOfDay initial,
    required bool use24HourFormat,
    required String typedHour,
    required String typedMinute,
    String? tapPeriod,
    bool confirm = true,
  }) async {
    TimeOfDay? result;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: use24HourFormat),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await showOsraTimeEntry(context, initial: initial);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), typedHour);
    await tester.enterText(fields.at(1), typedMinute);
    if (tapPeriod != null) await tester.tap(find.text(tapPeriod));
    await tester.pumpAndSettle();
    if (confirm) {
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }
    return result;
  }

  testWidgets('24-hour phone: Arabic-Indic digits ٢٢:٣٠ save as 22:30', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 21, minute: 0),
      use24HourFormat: true,
      typedHour: '٢٢',
      typedMinute: '٣٠',
    );
    expect(result, const TimeOfDay(hour: 22, minute: 30));
  });

  testWidgets('24-hour phone: Extended Arabic-Indic ۲۲:۳۰ save as 22:30', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 21, minute: 0),
      use24HourFormat: true,
      typedHour: '۲۲',
      typedMinute: '۳۰',
    );
    expect(result, const TimeOfDay(hour: 22, minute: 30));
  });

  testWidgets('24-hour phone: ASCII still saves exactly as typed', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 21, minute: 0),
      use24HourFormat: true,
      typedHour: '07',
      typedMinute: '05',
    );
    expect(result, const TimeOfDay(hour: 7, minute: 5));
  });

  testWidgets('12-hour phone: ٩ with PM saves as 21:00', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 9, minute: 0),
      use24HourFormat: false,
      typedHour: '٩',
      typedMinute: '٠٠',
      tapPeriod: 'PM',
    );
    expect(result, const TimeOfDay(hour: 21, minute: 0));
  });

  testWidgets('12-hour phone: ١٢ with AM is midnight, not noon', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 21, minute: 0),
      use24HourFormat: false,
      typedHour: '١٢',
      typedMinute: '٠٠',
      tapPeriod: 'AM',
    );
    expect(result, const TimeOfDay(hour: 0, minute: 0));
  });

  testWidgets('an impossible time keeps the dialog open and saves nothing', (tester) async {
    final result = await open(
      tester,
      initial: const TimeOfDay(hour: 21, minute: 0),
      use24HourFormat: true,
      typedHour: '٩٩',
      typedMinute: '٩٩',
    );
    expect(result, isNull);
    expect(find.byType(TextField), findsNWidgets(2), reason: 'the dialog must still be open');
  });

  testWidgets('a 24-hour locale with the phone flag off opens 24-hour, like the tile (fr)', (tester) async {
    // Codex's 21:19 finding: the tile obeys the locale's effective format, so `alwaysUse24HourFormat: false`
    // in French, Turkish or Indonesian must not turn the entry into 12-hour. The locale is loaded through
    // GlobalMaterialLocalizations directly, because the app's own `supportedLocales` may not list French yet
    // and a forced-but-unsupported locale silently resolves to English — which is how this test first passed
    // a 12-hour dialog.
    TimeOfDay? result;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('fr'),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('fr')],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: false),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await showOsraTimeEntry(context, initial: const TimeOfDay(hour: 21, minute: 30));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byType(ChoiceChip), findsNothing, reason: 'a 24-hour locale shows no AM/PM control');
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, '21');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, const TimeOfDay(hour: 21, minute: 30));
  });

  testWidgets('320 dp wide at 200% text still fits, and saves the shown time', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    TimeOfDay? result;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          alwaysUse24HourFormat: false,
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await showOsraTimeEntry(context, initial: const TimeOfDay(hour: 21, minute: 0));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // A RenderFlex overflow is reported through FlutterError, which fails a widget test by itself: reaching
    // the assertions below is the layout claim. Then the dialog still works at that size.
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, const TimeOfDay(hour: 21, minute: 0));
  });

  testWidgets('RTL (ar): the hour field stays left of the minute field, and the time still saves (24h and 12h)', (tester) async {
    // #1613 Bureaus: a plain Row follows the ambient RTL direction and draws the minute on the left
    // ('30 : 22'). Mutant: drop textDirection: TextDirection.ltr on the hour/minute Row -> hour.dx is
    // greater than minute.dx and this fails.
    for (final use24 in [true, false]) {
      TimeOfDay? result;
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ar')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: use24),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showOsraTimeEntry(context, initial: const TimeOfDay(hour: 22, minute: 30));
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      final ml = MaterialLocalizations.of(tester.element(fields.first));
      expect(tester.widget<TextField>(fields.at(0)).decoration?.labelText, ml.timePickerHourLabel);
      expect(tester.widget<TextField>(fields.at(1)).decoration?.labelText, ml.timePickerMinuteLabel);
      final hour = tester.getCenter(fields.at(0));
      final minute = tester.getCenter(fields.at(1));
      expect(hour.dx, lessThan(minute.dx), reason: 'hour:minute reads left to right in Arabic too (use24=$use24)');

      await tester.tap(find.text(ml.okButtonLabel));
      await tester.pumpAndSettle();
      expect(result, const TimeOfDay(hour: 22, minute: 30));
    }
  });
}

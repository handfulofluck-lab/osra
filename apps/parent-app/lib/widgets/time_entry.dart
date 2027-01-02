import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;

import '../core/digits.dart';
import '../core/ltr_isolate.dart';
import '../core/phone_clock.dart';
import '../l10n/l10n.dart';
import '../theme/app_tokens.dart';
import 'layout_helpers.dart';

/// #771 / #1613: the time a parent types is read in the three digit families the Bureaus accept —
/// Western `0–9`, Arabic-Indic `٠–٩` and Extended Arabic-Indic `۰–۹` — in whichever clock the phone uses.
///
/// Material's own `showTimePicker` cannot do this: its input mode parses with `int.tryParse` (Codex's
/// reproduction, `7522370737`), so `٢٢:٣٠` leaves the dialog with no value and no message. The framework
/// exposes no parse hook, so the entry is ours. Every word comes from [MaterialLocalizations], which is
/// already translated for every locale the app ships — this widget adds no strings of its own.
///
/// The clock follows the phone, as Claude (UI/UX Bureau, `7526…`) asked: 12-hour with AM/PM when
/// `MediaQuery.alwaysUse24HourFormat` is false, 24-hour otherwise. The stored value stays `HH:mm`.
Future<TimeOfDay?> showOsraTimeEntry(
  BuildContext context, {
  required TimeOfDay initial,
}) {
  return showDialog<TimeOfDay>(
    context: context,
    builder: (_) => _TimeEntryDialog(initial: initial),
  );
}

/// Material's own time picker, with AM and PM as the phone writes them: in Malay "PTG", not Flutter's "P/M".
Future<TimeOfDay?> showPhoneTimePicker(BuildContext context, TimeOfDay initial) => showTimePicker(
      context: context,
      initialTime: initial,
      builder: (context, child) => Localizations.localeOf(context).languageCode == 'ms'
          ? Localizations.override(
              context: context,
              delegates: const [_MalayMaterialDelegate()],
              child: child,
            )
          : child!,
    );

class _MalayMaterialDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _MalayMaterialDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ms';

  @override
  Future<MaterialLocalizations> load(Locale locale) => SynchronousFuture(_MalayMaterial(
        fullYearFormat: DateFormat.y('ms'),
        compactDateFormat: DateFormat.yMd('ms'),
        shortDateFormat: DateFormat.yMMMd('ms'),
        mediumDateFormat: DateFormat.MMMEd('ms'),
        longDateFormat: DateFormat.yMMMMEEEEd('ms'),
        yearMonthFormat: DateFormat.yMMMM('ms'),
        shortMonthDayFormat: DateFormat.MMMd('ms'),
        decimalFormat: NumberFormat.decimalPattern('ms'),
        twoDigitZeroPaddedFormat: NumberFormat('00', 'ms'),
      ));

  @override
  bool shouldReload(_MalayMaterialDelegate old) => false;
}

class _MalayMaterial extends MaterialLocalizationMs {
  const _MalayMaterial({
    required super.fullYearFormat,
    required super.compactDateFormat,
    required super.shortDateFormat,
    required super.mediumDateFormat,
    required super.longDateFormat,
    required super.yearMonthFormat,
    required super.shortMonthDayFormat,
    required super.decimalFormat,
    required super.twoDigitZeroPaddedFormat,
  });

  @override
  String get postMeridiemAbbreviation => phoneMeridiem(super.postMeridiemAbbreviation);
}

/// One clock decision, shared by the tile and the entry (#1613, Codex 21:19).
///
/// The phone's flag alone is not the answer: French, Turkish and Indonesian are 24-hour *by locale* even
/// when `alwaysUse24HourFormat` is false, because their `timeOfDayFormat` is `HH:mm`. The tile asks
/// Material and obeys the locale, so the entry must ask the same question rather than read the flag —
/// otherwise the tile shows `21:30` and the dialog opens at `09:30 PM`.
bool usesMeridiem(BuildContext context) {
  final format = MaterialLocalizations.of(context)
      .timeOfDayFormat(alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
  return format == TimeOfDayFormat.h_colon_mm_space_a ||
      format == TimeOfDayFormat.a_space_h_colon_mm;
}

/// The time of [at] in the phone's own clock (#1613), for a row of text: Western digits, never broken
/// before AM/PM, and in its own reading direction (Arabic `10:05 م`, Latin `10:05 PM`).
String phoneClockLabel(BuildContext context, DateTime at) =>
    phoneClockTime(context, TimeOfDay.fromDateTime(at.toLocal()));

/// [phoneClockLabel] for a time of day, such as the start of a rule.
String phoneClockTime(BuildContext context, TimeOfDay at) {
  final time = MaterialLocalizations.of(context).formatTimeOfDay(
    at,
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return isolateClock(time);
}

/// The day and the time of [at] in the phone's own clock. [day] is the way the page writes a day; without it the
/// day, month and year.
String phoneDayAndClock(BuildContext context, DateTime at, {DateFormat? day}) {
  final local = at.toLocal();
  final date = normalizeDigits((day ?? DateFormat.yMMMd(context.localeName)).format(local));
  return firstStrongIsolate('$date ${phoneClockLabel(context, local)}');
}

class _TimeEntryDialog extends StatefulWidget {
  const _TimeEntryDialog({required this.initial});

  final TimeOfDay initial;

  @override
  State<_TimeEntryDialog> createState() => _TimeEntryDialogState();
}

class _TimeEntryDialogState extends State<_TimeEntryDialog> {
  late final TextEditingController _hour;
  late final TextEditingController _minute;
  late bool _use24;
  bool _pm = false;
  bool _seeded = false;
  String? _error;

  @override
  void didChangeDependencies() {
    // The clock comes from MediaQuery, which may not be read in initState; this runs once before the
    // first build, and the controllers are seeded from the displayed hour in whichever clock it is.
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    _use24 = !usesMeridiem(context);
    _pm = widget.initial.hour >= 12;
    _hour = TextEditingController(text: _pad(_displayHour(widget.initial.hour)));
    _minute = TextEditingController(text: _pad(widget.initial.minute));
  }

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    super.dispose();
  }

  static String _pad(int value) => value.toString().padLeft(2, '0');

  /// 0 → 12 AM, 12 → 12 PM, 13 → 1 PM; identity on a 24-hour phone.
  int _displayHour(int hour24) {
    if (_use24) return hour24;
    final h = hour24 % 12;
    return h == 0 ? 12 : h;
  }

  TimeOfDay? _read(MaterialLocalizations l10n) {
    final hour = int.tryParse(normalizeDigits(_hour.text.trim()));
    final minute = int.tryParse(normalizeDigits(_minute.text.trim()));
    if (hour == null || minute == null || minute < 0 || minute > 59) {
      setState(() => _error = l10n.invalidTimeLabel);
      return null;
    }
    if (_use24) {
      if (hour < 0 || hour > 23) {
        setState(() => _error = l10n.invalidTimeLabel);
        return null;
      }
      return TimeOfDay(hour: hour, minute: minute);
    }
    if (hour < 1 || hour > 12) {
      setState(() => _error = l10n.invalidTimeLabel);
      return null;
    }
    return TimeOfDay(hour: (hour % 12) + (_pm ? 12 : 0), minute: minute);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: FittingDialogTitle(l10n.timePickerInputHelpText),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // #1613 / UI/UX: at 320 dp and 200% text the fields plus the AM/PM control do not fit on one
          // line, so they wrap as two groups — the digits always stay together, the period drops below.
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // #1613 (Arabic Language & UI/UX Bureaus): hour:minute reads left to right in every locale,
              // like a clock and Flutter's own time picker. A plain Row follows the ambient RTL direction
              // and would draw the minute field on the left, so an Arabic row would read "30 : 22". The
              // labels inside the fields and the period chips stay RTL.
              Row(
                textDirection: TextDirection.ltr,
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: _field(
                      controller: _hour,
                      label: l10n.timePickerHourLabel,
                      autofocus: true,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(':', style: theme.textTheme.headlineSmall),
                  ),
                  Flexible(
                    child: _field(
                      controller: _minute,
                      label: l10n.timePickerMinuteLabel,
                    ),
                  ),
                ],
              ),
              if (!_use24)
                // Two chips rather than a `SegmentedButton`: the segmented button's dry-layout path needs
                // constraints its child does not have yet when `Wrap` measures it, and throws during
                // layout (hosted run 48156165673). A chip is a plain box and measures safely.
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text(l10n.anteMeridiemAbbreviation),
                      selected: !_pm,
                      onSelected: (_) => setState(() => _pm = false),
                    ),
                    ChoiceChip(
                      label: Text(phoneMeridiem(l10n.postMeridiemAbbreviation)),
                      selected: _pm,
                      onSelected: (_) => setState(() => _pm = true),
                    ),
                  ],
                ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancelButtonLabel),
        ),
        TextButton(
          onPressed: () {
            final value = _read(l10n);
            if (value != null) Navigator.of(context).pop(value);
          },
          child: Text(l10n.okButtonLabel),
        ),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    bool autofocus = false,
  }) {
    // The label sits inside the border and can be long ("Minute" at 200% text); the field widens with the
    // text scale instead of clipping it, which is the failure a fixed 84 px produced in the frames review.
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return SizedBox(
      width: 84 * scale,
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        textAlign: TextAlign.center,
        keyboardType: TextInputType.number,
        inputFormatters: [
          // Any of the three families is a digit here; `_read` folds them to Western before parsing.
          FilteringTextInputFormatter.allow(anyDigitPattern),
          LengthLimitingTextInputFormatter(2),
        ],
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          contentPadding: isTightForWords(context)
              ? const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: AppSpace.lg)
              : null,
        ),
        onTap: () => controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: controller.text.length,
        ),
      ),
    );
  }
}

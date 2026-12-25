import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';

/// The dates of birth OSRA accepts (#1372): from the day after an 18th birthday today, up to today. Protection
/// ends on the 18th birthday, so an earlier date would be refused by the server after the form is finished.
DateTime firstChildBirthDate(DateTime now) => DateTime(now.year - 18, now.month, now.day + 1);
DateTime lastChildBirthDate(DateTime now) => DateTime(now.year, now.month, now.day);

/// [date] as a parent reads it, for example "15 June 2015", in the app's language with digits 0-9.
String birthDateText(BuildContext context, DateTime date) {
  final locale = Localizations.localeOf(context).languageCode;
  return normalizeDigits(DateFormat.yMMMMd(DateFormat.localeExists(locale) ? locale : 'en').format(date));
}

/// The line under a child's name.
String childBornText(BuildContext context, Child child) {
  final date = child.birthDate;
  return date == null ? context.l10n.birthDateMissing : context.l10n.bornOn(birthDateText(context, date));
}

/// A field that opens the calendar. The parent chooses a full date; nothing is filled in for them, because a
/// guessed date would decide which protections the child gets.
class BirthDateField extends ConsumerStatefulWidget {
  final DateTime? value;
  final ValueChanged<DateTime> onChanged;
  final String? errorText;
  final bool enabled;

  /// Off where the screen already says what the date is for.
  final bool showHelp;

  /// Needed inside an [AlertDialog]; see [FittingLabel.width].
  final double? width;
  const BirthDateField({
    super.key,
    required this.value,
    required this.onChanged,
    this.errorText,
    this.enabled = true,
    this.showHelp = true,
    this.width,
  });

  @override
  ConsumerState<BirthDateField> createState() => _BirthDateFieldState();
}

class _BirthDateFieldState extends ConsumerState<BirthDateField> {
  bool _focused = false;

  Future<void> _choose() async {
    FocusScope.of(context).unfocus();
    final now = ref.read(clockProvider)();
    final first = firstChildBirthDate(now);
    final last = lastChildBirthDate(now);
    final value = widget.value;
    // A stored date outside the range (a child who has turned 18) can't be the calendar's starting day.
    final inRange = value != null && !value.isBefore(first) && !value.isAfter(last);
    final chosen = await showDialog<DateTime>(
      context: context,
      builder: (_) => BirthDateDialog(value: inRange ? value : null, first: first, last: last),
    );
    if (chosen != null && mounted) widget.onChanged(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final value = widget.value;
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: widget.enabled,
        child: InkWell(
          onTap: widget.enabled ? _choose : null,
          onFocusChange: (focused) => setState(() => _focused = focused),
          borderRadius: BorderRadius.circular(4),
          child: FittingLabel(
            label: l10n.birthDateLabel,
            iconsInField: 1,
            width: widget.width,
            builder: (context, label) => InputDecorator(
              isEmpty: value == null,
              isFocused: _focused,
              decoration: InputDecoration(
                enabled: widget.enabled,
                labelText: label,
                helperText: widget.showHelp ? l10n.birthDateHelp : null,
                helperMaxLines: 4,
                errorText: widget.errorText,
                errorMaxLines: 5,
                suffixIcon: const Icon(Icons.calendar_today_outlined),
                border: const OutlineInputBorder(),
              ),
              // An empty line keeps the field as high as the text fields around it, before and after a date is chosen.
              child: Text(value == null ? '' : birthDateText(context, value), style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
        ),
      ),
    );
  }
}

/// The calendar, on the years first when there is no date yet.
///
/// Not `showDatePicker`, for two reasons. It offers typing, where "04/03/2015" is 4 March to one parent and April 3 to
/// another (UI/UX Bureau on #2047). And it takes a year alone as a date, the first of the month on screen: a parent who
/// chose 2014 and pressed OK would have saved 1 December 2014. Here OK stays off until a day is chosen.
class BirthDateDialog extends StatefulWidget {
  final DateTime? value;
  final DateTime first;
  final DateTime last;
  const BirthDateDialog({super.key, required this.value, required this.first, required this.last});

  @override
  State<BirthDateDialog> createState() => _BirthDateDialogState();
}

class _BirthDateDialogState extends State<BirthDateDialog> {
  late DateTime? _chosen = widget.value;

  /// The calendar does not say whether it shows years or days, so look.
  bool get _onYears {
    var found = false;
    void visit(Element element) {
      if (found || (found = element.widget is YearPicker)) return;
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    return found;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chosen = _chosen;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xl),
      titlePadding: EdgeInsets.zero,
      contentPadding: EdgeInsets.zero,
      // The dialog shrinks its own padding at large text sizes, which puts the title on the edge.
      title: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpace.xl, AppSpace.lg, AppSpace.xl, AppSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.birthDateLabel, style: Theme.of(context).textTheme.titleSmall),
            // Empty until a day is chosen, so the calendar does not move under the parent's finger.
            Text(chosen == null ? '' : birthDateText(context, chosen), style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
      content: SizedBox(
        width: 328,
        // Seven days share a small phone's width: above this size "15" loses its second digit. The title above shows
        // the chosen date at the parent's own text size.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: CalendarDatePicker(
            initialDate: widget.value,
            firstDate: widget.first,
            lastDate: widget.last,
            currentDate: widget.last,
            initialCalendarMode: widget.value == null ? DatePickerMode.year : DatePickerMode.day,
            // Refusing the first of the month here is what stops a year alone from becoming a date. Once a day is
            // chosen, a new year keeps that day and month.
            selectableDayPredicate: (_) => _chosen != null || !_onYears,
            onDateChanged: (date) => setState(() => _chosen = date),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        TextButton(
          onPressed: chosen == null ? null : () => Navigator.of(context).pop(chosen),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}

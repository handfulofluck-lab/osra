import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';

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
  const BirthDateField({super.key, required this.value, required this.onChanged, this.errorText, this.enabled = true, this.showHelp = true});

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
    final chosen = await showDatePicker(
      context: context,
      initialDate: inRange ? value : null,
      firstDate: first,
      lastDate: last,
      currentDate: last,
      initialDatePickerMode: inRange ? DatePickerMode.day : DatePickerMode.year,
      helpText: context.l10n.birthDateLabel,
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
          child: InputDecorator(
            isEmpty: value == null,
            isFocused: _focused,
            decoration: InputDecoration(
              enabled: widget.enabled,
              labelText: l10n.birthDateLabel,
              helperText: widget.showHelp ? l10n.birthDateHelp : null,
              helperMaxLines: 4,
              errorText: widget.errorText,
              errorMaxLines: 5,
              suffixIcon: const Icon(Icons.calendar_today_outlined),
              border: const OutlineInputBorder(),
            ),
            child: value == null ? null : Text(birthDateText(context, value), style: Theme.of(context).textTheme.bodyLarge),
          ),
        ),
      ),
    );
  }
}

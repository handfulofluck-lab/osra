import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

import 'digits.dart';
import 'ltr_isolate.dart';

/// Where the app keeps the phone's 12 or 24-hour setting for the background wake.
///
/// Android gives that setting only to an app with a screen. A notification is written without one, and the engine
/// then answers "12-hour" on every phone, so the app saves what it saw when it was last open.
const kPhoneUses24HourKey = 'phone_uses_24_hour_clock';

/// A time as [MaterialLocalizations] wrote it, ready for a sentence: Western digits, never broken before AM/PM, and
/// in its own reading direction.
String isolateClock(String time) =>
    firstStrongIsolate(normalizeDigits(phoneMeridiem(time)).replaceAll(' ', '\u00A0'));

/// [text] with AM and PM as the phone itself writes them.
///
/// Flutter's Malay texts say "P/M" for the afternoon, which no Malay phone shows. The date texts, from the same list
/// that phones use (CLDR), have the right word, "PTG" (Indonesian and Malay Language Bureau, 25 Dec 2026, #2265).
String phoneMeridiem(String text) => text.contains('P/M')
    ? text.replaceAll('P/M', DateFormat('a', 'ms').format(DateTime(2026, 1, 1, 12)))
    : text;

/// The time of [at] in the phone's own clock (#1613), for text that is written without a `BuildContext`, such as a
/// notification. [at] is used as it is, so convert it to the zone to show first. A widget calls `phoneClockLabel`.
///
/// A language that always writes 24 hours, such as French, does so here too.
String phoneClockText(
  DateTime at, {
  required String localeName,
  required bool use24Hour,
}) {
  final language = localeName.split(RegExp('[_-]')).first;
  final locale = Locale(kMaterialSupportedLanguages.contains(language) ? language : 'en');
  // Flutter's own texts are ready at once, although `load` is declared as a Future.
  late MaterialLocalizations material;
  unawaited(GlobalMaterialLocalizations.delegate.load(locale).then((value) => material = value));
  return isolateClock(material.formatTimeOfDay(
    TimeOfDay.fromDateTime(at),
    alwaysUse24HourFormat: use24Hour,
  ));
}

/// The phone's setting now, for a text that is made without a `BuildContext` while the app is open. It is the value
/// `MediaQuery.alwaysUse24HourFormatOf` starts from. A notification uses [savedPhoneUses24Hour] instead.
bool phoneUses24HourNow() =>
    WidgetsBinding.instance.platformDispatcher.alwaysUse24HourFormat;

/// The saved setting. Before the app has saved one, notifications keep the 24-hour clock they always had.
bool savedPhoneUses24Hour(SharedPreferences prefs) =>
    prefs.getBool(kPhoneUses24HourKey) ?? true;

/// Saves the phone's setting for the background wake whenever it changes.
class RememberPhoneClock extends StatefulWidget {
  const RememberPhoneClock({super.key, required this.child});

  final Widget child;

  @override
  State<RememberPhoneClock> createState() => _RememberPhoneClockState();
}

class _RememberPhoneClockState extends State<RememberPhoneClock> {
  bool? _saved;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final use24 = MediaQuery.alwaysUse24HourFormatOf(context);
    if (use24 == _saved) return;
    _saved = use24;
    unawaited(_save(use24));
  }

  Future<void> _save(bool use24) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kPhoneUses24HourKey, use24);
    } catch (_) {
      // The notification then keeps the clock it had.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

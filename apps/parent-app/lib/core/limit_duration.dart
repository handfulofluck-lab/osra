import '../l10n/app_localizations.dart';

/// A screen-time or app limit in full words (#1557, Karim 5 Dec 2026: "6 hours and 10 minutes",
/// never "370 min" or "6 h 10 min"): "45 minutes", "1 hour", "4 hours and 30 minutes",
/// "1 hour and 1 minute". Each language's plural rules come from its ARB (Arabic dual included).
String formatLimitDuration(AppLocalizations l10n, int minutes) {
  final m = minutes < 0 ? 0 : minutes;
  if (m < 60) return l10n.durationMinutes(m);
  final hours = m ~/ 60;
  final rest = m % 60;
  return rest == 0 ? l10n.durationHours(hours) : l10n.durationHoursMinutes(hours, rest);
}

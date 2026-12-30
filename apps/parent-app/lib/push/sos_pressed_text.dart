import '../api/models.dart';
import '../features/alerts/alerts_screen.dart' show alertTimeByDay, formatAlertDetailTime;
import '../l10n/l10n.dart';

/// "SOS pressed at 14:05.", or "SOS pressed at 14:05. It arrived late." when it reached OSRA well after the press (#2027).
/// "SOS received at 22:00." when only the arrival is known. For the open alert. Null for another kind of alert, or without a time.
String? sosPressedText(Alert alert,
    {required AppLocalizations l10n, required bool use24Hour, DateTime? now}) {
  final pressedAt = alert.category == 'sos' ? alert.sosPressedAt : null;
  if (pressedAt == null) return null;
  final when = formatAlertDetailTime(pressedAt,
      l10n: l10n, localeName: l10n.localeName, use24Hour: use24Hour, now: now);
  if (!alert.sosPressKnown) return l10n.alertSosReceivedWhen(when);
  return alert.sosArrivedLate
      ? l10n.alertSosPressedLate(when)
      : l10n.alertSosPressedWhen(when);
}

/// The same for a notification, which already says "SOS pressed" in its title: "At 14:05." or "At 14:05. Arrived late."
/// "Received at 22:00." when only the arrival is known. A closed notification shows one line, and the longer sentence lost its time there.
String? sosPressedBanner(Alert alert,
    {required AppLocalizations l10n, required bool use24Hour, DateTime? now}) {
  final pressedAt = alert.category == 'sos' ? alert.sosPressedAt : null;
  if (pressedAt == null) return null;
  if (!alert.sosPressKnown) {
    return alertTimeByDay(pressedAt,
        localeName: l10n.localeName,
        use24Hour: use24Hour,
        now: now,
        today: l10n.alertSosReceivedToday,
        yesterday: l10n.alertSosReceivedYesterday,
        onDate: l10n.alertSosReceivedDate);
  }
  final late = alert.sosArrivedLate;
  return alertTimeByDay(pressedAt,
      localeName: l10n.localeName,
      use24Hour: use24Hour,
      now: now,
      today: late ? l10n.alertSosBannerTodayLate : l10n.alertSosBannerToday,
      yesterday: late
          ? l10n.alertSosBannerYesterdayLate
          : l10n.alertSosBannerYesterday,
      onDate: late ? l10n.alertSosBannerDateLate : l10n.alertSosBannerDate);
}

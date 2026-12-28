import '../api/models.dart';
import '../features/alerts/alerts_screen.dart' show formatAlertDetailTime;
import '../l10n/l10n.dart';

/// "SOS pressed at 14:05.", or "SOS pressed at 14:05. It arrived late." when it reached OSRA well after the press (#2027).
/// One sentence for the notification and the open alert. Null for another kind of alert, or without a time.
String? sosPressedText(Alert alert,
    {required AppLocalizations l10n, DateTime? now}) {
  final pressedAt = alert.category == 'sos' ? alert.sosPressedAt : null;
  if (pressedAt == null) return null;
  final when = formatAlertDetailTime(pressedAt,
      l10n: l10n, localeName: l10n.localeName, now: now);
  return alert.sosArrivedLate
      ? l10n.alertSosPressedLate(when)
      : l10n.alertSosPressedWhen(when);
}

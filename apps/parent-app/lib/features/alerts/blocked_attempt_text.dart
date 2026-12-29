import 'package:flutter/widgets.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../widgets/time_entry.dart' show phoneClockLabel;
import 'app_alert_presentation.dart' show isParentDecisionAlert;

/// Categories the server groups in place via `blockedAttemptWindow` (`attemptCount` + `lastActivityAt`).
bool isGroupedBlockedAlertCategory(String category) =>
    category == 'app_blocked' || category == 'web_threat';

/// Whether [alert] represents repeated blocked attempts (`attemptCount > 1`) rather than a single
/// event or a parent-decision request (time / access request).
bool hasGroupedBlockedAttempts(Alert alert) =>
    isGroupedBlockedAlertCategory(alert.category) &&
    !isParentDecisionAlert(alert) &&
    alert.attemptCount > 1;

/// The latest blocked-attempt timestamp for [alert], preferring the server's `lastActivityAt`
/// (and legacy `latestAt`/`lastAt` metadata) over any later unrelated `updatedAt` (e.g. an ack).
DateTime? blockedAttemptLatestAt(Alert alert) {
  if (alert.lastActivityAt != null) return alert.lastActivityAt;
  for (final key in const ['latestAt', 'lastAt']) {
    final raw = alert.metadata[key];
    if (raw is String && raw.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(raw.trim());
      if (parsed != null) return parsed;
    }
  }
  return alert.createdAt ?? alert.updatedAt;
}

/// Picks the fresher copy when both a tapped snapshot ([baseline]) and a live lookup ([candidate])
/// exist for a grouped blocked alert, so a stale cached provider page never rolls back a higher
/// `attemptCount` or newer `lastActivityAt`.
Alert selectFresherBlockedAlert(Alert baseline, Alert? candidate) {
  if (candidate == null || candidate.id != baseline.id) return baseline;
  if (baseline.isNewerThan(candidate)) return baseline;
  return candidate;
}

/// Localized repeat-count line (`p14GroupedCount`, e.g. "4 times · last 11:48") for grouped
/// blocked-app and blocked-site alerts (#2517). Returns `null` for 1-try alerts, requests, and
/// unrelated categories so they keep their existing wording.
String? blockedAttemptCountLine(BuildContext context, Alert alert) {
  if (!hasGroupedBlockedAttempts(alert)) return null;
  final latestAt = blockedAttemptLatestAt(alert);
  if (latestAt == null) return null;
  return context.l10n.p14GroupedCount(
    alert.attemptCount,
    phoneClockLabel(context, latestAt),
  );
}

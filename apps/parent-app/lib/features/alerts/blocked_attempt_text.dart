import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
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

bool _isSiteNameRedacted(Alert alert) =>
    alert.metadata['siteNameWithheld'] == true ||
    alert.metadata['siteNameDeleted'] == true;

Map<String, dynamic> _redactedMetadata(Alert baseline, Alert candidate) {
  final merged = Map<String, dynamic>.from(baseline.metadata)..remove('domain');
  if (candidate.metadata['siteNameWithheld'] == true) {
    merged['siteNameWithheld'] = true;
  }
  if (candidate.metadata['siteNameDeleted'] == true) {
    merged['siteNameDeleted'] = true;
  }
  return merged;
}

/// Picks the fresher copy when both an adopted snapshot ([baseline]) and a live lookup ([candidate])
/// exist for a grouped blocked alert, so a stale refresh or an equal-count response missing
/// `lastActivityAt` never rolls back `attemptCount` or the latest attempt time, an unchanged tie
/// leaves the original snapshot untouched (#1708), and review state or site-name redaction stays
/// authoritative.
Alert selectFresherBlockedAlert(Alert baseline, Alert? candidate) {
  if (candidate == null ||
      candidate.id != baseline.id ||
      candidate.childId != baseline.childId ||
      candidate.category != baseline.category) {
    return baseline;
  }
  final baseTime = blockedAttemptLatestAt(baseline);
  final candTime = blockedAttemptLatestAt(candidate);

  final candidateHigherCount = candidate.attemptCount > baseline.attemptCount;
  final baselineHigherCount = baseline.attemptCount > candidate.attemptCount;
  final candidateNewerTime = !baselineHigherCount &&
      candTime != null &&
      (baseTime == null ||
          (baseline.lastActivityAt == null && candidate.lastActivityAt != null) ||
          candTime.isAfter(baseTime));
  final baselineNewerTime = baseTime != null &&
      (candTime == null ||
          (baseline.lastActivityAt != null && candidate.lastActivityAt == null) ||
          baseTime.isAfter(candTime));
  final candidateRedactsSite =
      _isSiteNameRedacted(candidate) && !_isSiteNameRedacted(baseline);

  if (candidateHigherCount || candidateNewerTime) {
    return candidate;
  }
  if (baselineHigherCount || baselineNewerTime) {
    return baseline.copyWith(
      acknowledged: candidate.acknowledged,
      updatedAt: candidate.updatedAt ?? baseline.updatedAt,
      metadata: candidateRedactsSite ? _redactedMetadata(baseline, candidate) : null,
    );
  }
  if (candidateRedactsSite || candidate.acknowledged != baseline.acknowledged) {
    return baseline.copyWith(
      acknowledged: candidate.acknowledged,
      updatedAt: candidate.updatedAt ?? baseline.updatedAt,
      metadata: candidateRedactsSite ? _redactedMetadata(baseline, candidate) : null,
    );
  }
  return baseline;
}

/// Localized repeat-count line (`p14GroupedCount`, e.g. "4 times · last 11:48") for grouped
/// blocked-app and blocked-site alerts (#2517). When the latest attempt falls on a different local
/// calendar day than the first attempt (`createdAt`), prefixes the `{time}` slot with `MMMd` in
/// the list's existing format. Returns `null` for 1-try alerts, requests, and unrelated categories
/// so they keep their existing wording.
String? blockedAttemptCountLine(BuildContext context, Alert alert) {
  if (!hasGroupedBlockedAttempts(alert)) return null;
  final latestAt = blockedAttemptLatestAt(alert);
  if (latestAt == null) return null;
  final latestLocal = latestAt.toLocal();
  final firstLocal = alert.createdAt?.toLocal();
  final crossDay = firstLocal != null &&
      (firstLocal.year != latestLocal.year ||
          firstLocal.month != latestLocal.month ||
          firstLocal.day != latestLocal.day);
  final clock = phoneClockLabel(context, latestLocal);
  final String timeLabel;
  if (crossDay) {
    final localeName = context.localeName;
    final resolvedLocale = DateFormat.localeExists(localeName)
        ? localeName
        : (localeName.toLowerCase().startsWith('ar') ? 'ar' : 'en');
    timeLabel = firstStrongIsolate(
      '${normalizeDigits(DateFormat.MMMd(resolvedLocale).format(latestLocal))} $clock',
    );
  } else {
    timeLabel = clock;
  }
  return context.l10n.p14GroupedCount(alert.attemptCount, timeLabel);
}

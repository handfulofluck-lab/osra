import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../widgets/time_entry.dart' show phoneClockLabel;
import 'app_alert_presentation.dart'
    show isIphoneAccessRequestAlert, isParentDecisionAlert;

/// Categories the server groups in place via `blockedAttemptWindow` (`attemptCount` + `lastActivityAt`).
bool isGroupedBlockedAlertCategory(String category) =>
    category == 'app_blocked' || category == 'web_threat';

/// Whether [alert] is a grouped blocked-app or blocked-site alert (excluding parent-decision
/// access/time requests and iPhone access requests that share the `app_blocked` category).
bool isGroupedBlockedAlert(Alert alert) =>
    isGroupedBlockedAlertCategory(alert.category) &&
    !isParentDecisionAlert(alert) &&
    !isIphoneAccessRequestAlert(alert);

/// Whether [alert] represents repeated blocked attempts (`attemptCount > 1`) rather than a single
/// event or a parent-decision request (time / access request).
bool hasGroupedBlockedAttempts(Alert alert) =>
    isGroupedBlockedAlert(alert) && alert.attemptCount > 1;

/// Explicit activity timestamp reported by the server (`lastActivityAt` or legacy `latestAt`/`lastAt`
/// metadata), ignoring `createdAt` and unrelated `updatedAt`.
DateTime? _explicitBlockedAttemptAt(Alert alert) {
  DateTime? latest = alert.lastActivityAt;
  for (final key in const ['latestAt', 'lastAt']) {
    final raw = alert.metadata[key];
    if (raw is String && raw.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(raw.trim());
      if (parsed != null && (latest == null || parsed.isAfter(latest))) {
        latest = parsed;
      }
    }
  }
  return latest;
}

/// The latest blocked-attempt timestamp for [alert], preferring the newest explicit attempt time
/// (`lastActivityAt` / legacy `latestAt` / `lastAt`) over `createdAt` or any unrelated `updatedAt`.
DateTime? blockedAttemptLatestAt(Alert alert) =>
    _explicitBlockedAttemptAt(alert) ?? alert.createdAt ?? alert.updatedAt;

bool _isSiteNameDeleted(Alert alert) =>
    alert.metadata['siteNameDeleted'] == true;

bool _isSiteNameWithheld(Alert alert) =>
    alert.metadata['siteNameWithheld'] == true;

DateTime? _laterOf(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return b.isAfter(a) ? b : a;
}

/// Merges a live lookup ([candidate]) with the adopted snapshot ([baseline]) for a grouped blocked
/// alert:
/// - `attemptCount` and the explicit latest attempt time each advance monotonically and independently,
///   so neither a higher count missing `lastActivityAt`, a higher count with an older timestamp, nor
///   a stale refresh can ever move the displayed attempt time backwards.
/// - `siteNameDeleted` is permanent across reordered/stale replies (always removing `domain`).
/// - `siteNameWithheld` stays private across cached, stale, or older/missing-time replies, and is
///   cleared only when [allowWithheldRestore] is true (a fresh post-open network load) and the
///   permitted reply is neither stale nor older/missing on activity time.
/// - An unchanged tie leaves [baseline] untouched (#1708).
Alert selectFresherBlockedAlert(
  Alert baseline,
  Alert? candidate, {
  bool allowWithheldRestore = false,
}) {
  if (candidate == null ||
      candidate.id != baseline.id ||
      candidate.childId != baseline.childId ||
      candidate.category != baseline.category) {
    return baseline;
  }

  final baseActivity = _explicitBlockedAttemptAt(baseline);
  final candActivity = _explicitBlockedAttemptAt(candidate);
  final mergedCount = math.max(baseline.attemptCount, candidate.attemptCount);
  final mergedActivity = _laterOf(baseActivity, candActivity);

  final baseDeleted = _isSiteNameDeleted(baseline);
  final candDeleted = _isSiteNameDeleted(candidate);
  final mergedDeleted = baseDeleted || candDeleted;

  final baseWithheld = _isSiteNameWithheld(baseline);
  final candWithheld = _isSiteNameWithheld(candidate);

  final candidateTimeIsOlderOrMissing = baseActivity != null &&
      (candActivity == null || baseActivity.isAfter(candActivity));
  final candidateIsStale = candidate.attemptCount < baseline.attemptCount ||
      (candidate.attemptCount == baseline.attemptCount &&
          candidateTimeIsOlderOrMissing);
  final canRestoreWithheld = allowWithheldRestore &&
      !mergedDeleted &&
      !candWithheld &&
      !candidateIsStale &&
      !candidateTimeIsOlderOrMissing;

  final mergedWithheld = mergedDeleted
      ? false
      : (candWithheld || (baseWithheld && !canRestoreWithheld));

  final countChanged = mergedCount != baseline.attemptCount;
  final activityAdvanced = mergedActivity != null &&
      (baseActivity == null || mergedActivity.isAfter(baseActivity));
  final ackChanged = candidate.acknowledged != baseline.acknowledged;
  final deletionChanged = mergedDeleted != baseDeleted;
  final withheldChanged = mergedWithheld != baseWithheld;

  // Unchanged tie: keep the original snapshot untouched (#1708).
  if (!countChanged &&
      !activityAdvanced &&
      !ackChanged &&
      !deletionChanged &&
      !withheldChanged) {
    return baseline;
  }

  final newlyRedacted = (candDeleted && !baseDeleted) ||
      (!mergedDeleted && candWithheld && !baseWithheld);
  final useCandidateBase = newlyRedacted ||
      (!candidateIsStale &&
          (candidate.attemptCount > baseline.attemptCount ||
              (candActivity != null &&
                  (baseActivity == null ||
                      candActivity.isAfter(baseActivity))) ||
              (baseWithheld && !mergedWithheld)));

  final source = useCandidateBase ? candidate : baseline;
  final mergedMeta = Map<String, dynamic>.from(source.metadata);
  if (mergedDeleted) {
    mergedMeta['siteNameDeleted'] = true;
    mergedMeta.remove('siteNameWithheld');
    mergedMeta.remove('domain');
  } else if (mergedWithheld) {
    mergedMeta['siteNameWithheld'] = true;
    mergedMeta.remove('domain');
  } else if (baseWithheld && !candWithheld) {
    mergedMeta.remove('siteNameWithheld');
  }

  return source.copyWith(
    attemptCount: mergedCount,
    lastActivityAt: mergedActivity ?? source.lastActivityAt,
    acknowledged: candidate.acknowledged,
    updatedAt: candidate.updatedAt ?? source.updatedAt,
    metadata: mergedMeta,
  );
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

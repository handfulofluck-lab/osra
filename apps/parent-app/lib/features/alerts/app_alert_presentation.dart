import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/date_formatting.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/app_localizations.dart';

bool isAccessRequestAlert(Alert alert) {
  if (alert.category != 'app_blocked') return false;
  final marker = alert.metadata['requestType'];
  if (marker != null) return marker == 'access';
  return alert.title == 'Access requested';
}

/// #599: iPhone shield "Request access" for non-daily-limit shields (blocked app, bedtime,
/// school hours, routine) sends `category: 'app_blocked'`, `title: 'Child asked for access'`
/// with no `packageId` / `appName` and no `requestType` (Apple ManagedSettings exposes only an
/// opaque ApplicationToken). Kept strictly separate from [isAccessRequestAlert] so Allow / Keep
/// blocked actions never render without a `packageId`.
bool isIphoneAccessRequestAlert(Alert alert) {
  if (alert.category != 'app_blocked') return false;
  if (alert.requestedScreenTimeMinutes != null) return false;
  if (alert.metadata['requestType'] != null) return false;
  if (appAlertPackageId(alert).isNotEmpty) return false;
  final appName = alert.metadata['appName']?.toString().trim() ?? '';
  if (appName.isNotEmpty) return false;
  return alert.title.trim() == 'Child asked for access';
}

bool isParentDecisionAlert(Alert alert) =>
    isAccessRequestAlert(alert) || alert.requestedScreenTimeMinutes != null;

/// Whether a parent-decision request already carries a recorded decision receipt
/// (server resolution object or legacy metadata resolution), even if a delayed
/// summary re-opened `acknowledged: false` (#1709).
bool hasParentRequestResolution(Alert alert) {
  if (alert.timeRequestResolution != null ||
      alert.accessRequestResolution != null) {
    return true;
  }
  final resolution = alert.metadata['resolution']?.toString();
  return resolution == 'allowed' || resolution == 'kept_blocked';
}

/// Whether a request alert still needs a parent decision (#1709).
/// Decided or expired requests never count on the Requests badge or pin as open.
bool isPendingParentRequest(Alert alert) {
  if (alert.acknowledged) return false;
  if (hasParentRequestResolution(alert)) return false;
  if (alert.timeRequestExpired) return false;
  return true;
}

/// Local calendar day grouping key (`yyyy-MM-dd`) for Alerts / Requests sections (#1709).
/// Always uses the phone's local date when a timestamp is present so section headers
/// ("Today" / "Yesterday") match [formatP14DayHeader] and the local clock on each tile;
/// falls back to [Alert.timeRequestDay] only when no timestamp exists.
String alertLocalDayKey(Alert alert) {
  final ts = alert.effectiveTimestamp;
  if (ts != null) return dayKey(ts.toLocal());
  return alert.timeRequestDay ?? 'Unknown';
}

/// Formats a server-supplied family-local calendar date (`yyyy-mm-dd`) without client clock maths (#1602).
String? formatTimeRequestDay(String? isoDay, String localeName) {
  if (isoDay == null) return null;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(isoDay.trim());
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final parsed = DateTime(year, month, day);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  final isArabic = localeName.toLowerCase().startsWith('ar');
  final resolvedLocale = DateFormat.localeExists(localeName)
      ? localeName
      : (isArabic ? 'ar' : 'en');
  return firstStrongIsolate(
    normalizeDigits(DateFormat.MMMd(resolvedLocale).format(parsed)),
  );
}

String formatTimeRequestTimestamp(
  BuildContext context,
  DateTime at, {
  DateTime? now,
  bool forceDate = false,
}) {
  final local = at.toLocal();
  final material = MaterialLocalizations.of(context);
  final time = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  ).replaceAll(' ', '\u00A0'); // AM/PM stays beside its time.
  final sameDay =
      !forceDate && DateUtils.isSameDay(local, (now ?? DateTime.now()).toLocal());
  final label = sameDay ? time : '${material.formatMediumDate(local)} · $time';
  return firstStrongIsolate(normalizeDigits(label));
}

String appAlertPackageId(Alert alert) =>
    alert.metadata['packageId']?.toString().trim() ?? '';

typedef AppAlertIdentity = ({
  String name,
  InstalledApp? installed,
  bool packageFallback,
});

AppAlertIdentity resolveAppAlertIdentity(
  Alert alert,
  InstalledAppsReport? report, {
  required String fallbackName,
}) {
  final packageId = appAlertPackageId(alert);
  final installed =
      report?.apps.where((app) => app.packageId == packageId).firstOrNull;
  final installedName = installed?.label.trim() ?? '';
  if (installedName.isNotEmpty && installedName != packageId) {
    return (name: installedName, installed: installed, packageFallback: false);
  }
  final metadataName = alert.metadata['appName']?.toString().trim() ?? '';
  if (metadataName.isNotEmpty && metadataName != packageId) {
    return (name: metadataName, installed: installed, packageFallback: false);
  }
  return (
    name: packageId.isEmpty ? fallbackName : packageId,
    installed: installed,
    packageFallback: packageId.isNotEmpty,
  );
}

InstalledAppsReport? alertInstalledAppsReport(
  List<DeviceApps>? devices,
  String? deviceId,
) {
  if (devices == null) return null;
  final matching =
      devices.where((item) => item.deviceId == deviceId).firstOrNull;
  if (matching != null) return matching.report;
  var merged = const InstalledAppsReport();
  for (final device in devices) {
    merged = merged.merge(device.report);
  }
  return merged;
}

String isolateAppAlertName(AppAlertIdentity identity) =>
    identity.packageFallback
        ? ltrIsolate(identity.name)
        : firstStrongIsolate(identity.name);

String _childName(String? name, AppLocalizations l10n) {
  final trimmed = name?.trim();
  return firstStrongIsolate(
    trimmed == null || trimmed.isEmpty ? l10n.childFallback : trimmed,
  );
}

String appAlertTitle({
  required Alert alert,
  required AppLocalizations l10n,
  required String? childName,
  required AppAlertIdentity identity,
}) {
  final child = _childName(childName, l10n);
  final minutes = alert.requestedScreenTimeMinutes;
  if (minutes != null) {
    if (alert.timeRequestExpired) {
      final date = formatTimeRequestDay(alert.timeRequestDay, l10n.localeName);
      if (date != null) {
        return l10n.timeRequestTitleOnDate(child, minutes, date);
      }
      return l10n.homeTimeRequestTitle(child, minutes);
    }
    return l10n.timeRequestTitle(child, minutes);
  }
  if (isIphoneAccessRequestAlert(alert)) {
    return l10n.iphoneAccessRequestTitle(child);
  }
  final app = isolateAppAlertName(identity);
  if (isAccessRequestAlert(alert)) return l10n.accessRequestTitle(child, app);
  final appName = alert.metadata['appName']?.toString().trim() ?? '';
  if (appAlertPackageId(alert).isEmpty && appName.isEmpty) {
    return l10n.alertTitleAppBlocked;
  }
  return l10n.accessRequestBlockedTitle(app, child);
}

String appAlertBody({
  required Alert alert,
  required AppLocalizations l10n,
  required String? childName,
}) {
  if (alert.requestedScreenTimeMinutes != null) {
    if (alert.timeRequestExpired) {
      final date = formatTimeRequestDay(alert.timeRequestDay, l10n.localeName);
      return date != null
          ? l10n.extraScreenTimeForDate(date)
          : l10n.extraScreenTimeExpired;
    }
    return l10n.extraScreenTimeToday;
  }
  final child = _childName(childName, l10n);
  if (isIphoneAccessRequestAlert(alert)) {
    return l10n.iphoneAccessRequestBody(child);
  }
  return isAccessRequestAlert(alert)
      ? l10n.accessRequestBody(child)
      : l10n.accessRequestBlockedBody(child);
}

String accessApproveDisclosure({
  required AppLocalizations l10n,
  required AppAlertIdentity identity,
}) =>
    l10n.accessRequestDisclosure(isolateAppAlertName(identity));

String accessApproveError({
  required AppLocalizations l10n,
  required AppAlertIdentity identity,
}) =>
    l10n.accessRequestAllowFailed(isolateAppAlertName(identity));

String accessReadOnlyLine({
  required AppLocalizations l10n,
  required String owner,
}) =>
    l10n.accessRequestReadOnly(firstStrongIsolate(owner));

String _timeSuffix(DateTime? resolvedAt) {
  if (resolvedAt == null) return '';
  final time = DateFormat('HH:mm', 'en').format(resolvedAt.toLocal());
  return ' · ${ltrIsolate(normalizeDigits(time))}';
}

String accessResolvedLine({
  required AppLocalizations l10n,
  required String? resolution,
  required AppAlertIdentity identity,
  String? resolvedByName,
  DateTime? resolvedAt,
}) {
  if (resolution != 'allowed' && resolution != 'kept_blocked') {
    return l10n.accessRequestHandled;
  }
  final app = isolateAppAlertName(identity);
  final suffix = _timeSuffix(resolvedAt);
  final name = resolvedByName?.trim();
  if (name != null && name.isNotEmpty) {
    final actor = firstStrongIsolate(name);
    return resolution == 'allowed'
        ? l10n.accessRequestAllowedBy(actor, app, suffix)
        : l10n.accessRequestKeptBlockedBy(actor, app, suffix);
  }
  return resolution == 'allowed'
      ? l10n.accessRequestAllowedByYou(app, suffix)
      : l10n.accessRequestKeptBlockedByYou(app, suffix);
}

String accessResolvedSnack({
  required AppLocalizations l10n,
  required String resolution,
  required AppAlertIdentity identity,
}) {
  final app = isolateAppAlertName(identity);
  return switch (resolution) {
    'allowed' => l10n.accessRequestAllowedSnack(app),
    'kept_blocked' => l10n.accessRequestKeptBlockedSnack(app),
    _ => l10n.accessRequestHandled,
  };
}

String accessAllowSemantics({
  required AppLocalizations l10n,
  required AppAlertIdentity identity,
}) =>
    l10n.accessRequestAllowLabel(isolateAppAlertName(identity));

String accessDenySemantics({
  required AppLocalizations l10n,
  required AppAlertIdentity identity,
}) =>
    l10n.accessRequestKeepBlockedLabel(isolateAppAlertName(identity));

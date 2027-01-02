import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:intl/intl.dart';

import '../core/digits.dart';
import '../core/ltr_isolate.dart';
import '../core/owner_presence.dart';
import '../core/phone_clock.dart';
import '../l10n/l10n.dart';

/// A read the caller's invite does not cover (ADR-0014 amendment, decision 7).
///
/// The API answers `403 { error: "permission_required", permission: "alerts" }` for a guardian whose
/// invite lacks the permission. The parent app must say **that** rather than "failed to load": a
/// guardian who sees a generic error cannot tell a bug from a decision their owner made, and decision 7
/// is that the screen names the fix — the owner can grant it.
class ReadPermissionRequired {
  /// The permission the server refused, e.g. `alerts`.
  final String permission;

  const ReadPermissionRequired(this.permission);

  /// The refusal carried by [error], or null when it is something else.
  ///
  /// Only a `403` with the server's own `permission_required` error counts. A plain `403` can also mean
  /// `cross_child_forbidden` or a revoked session, and telling a guardian to ask the owner for access
  /// when the real problem is a stale token would send them to the wrong person.
  /// Whether [error] is a refusal at all, for a screen that wants to suppress the raw error text
  /// without needing the permission name.
  static bool isRefusal(Object error) => error is DioException && from(error) != null;

  static ReadPermissionRequired? from(DioException error) {
    if (error.response?.statusCode != 403) return null;
    final data = error.response?.data;
    if (data is! Map) return null;
    if (data['error'] != 'permission_required') return null;
    final permission = data['permission'];
    if (permission is! String || permission.isEmpty) return null;
    return ReadPermissionRequired(permission);
  }
}

/// What to show for a refused read: decision 7's sentence, naming the owner, in the app's language.
///
/// The permission itself is not interpolated: a guardian does not know the invite vocabulary, and
/// `alerts` in the middle of an Arabic sentence reads as a bug. The permission is kept on
/// [ReadPermissionRequired] for logging and for a future screen that explains each one.
String permissionRequiredMessage(AppLocalizations l10n) => l10n.readPermissionRequired;


/// The text a screen shows when a gated read fails: decision 7's sentence for a refusal, the screen's
/// own message for anything else.
///
/// One helper rather than five copies, because the distinction that matters is *which* errors count as a
/// refusal, and that is already decided in [ReadPermissionRequired.from]. The fallback is a callback so a
/// screen that builds its message from the error does not pay for it on the refusal path.
String readErrorText(AppLocalizations l10n, Object error, String Function() fallback) {
  final refusal = error is DioException ? ReadPermissionRequired.from(error) : null;
  if (refusal != null) return l10n.readPermissionRequired;
  // Issue #437: a write refused for consent says which consent problem it is, and the screen's own
  // message stays for everything else.
  return consentWriteError(l10n, error) ?? fallback();
}


/// Whether **any** of these reads was refused (ADR-0014 amendment, decision 7 + #406).
///
/// One banner for the whole map: the permission belongs to the guardian, not to a child, so a screen that
/// renders several children must not show one notice per child. Loading and data are never a refusal, and a
/// plain error stays the screen's own problem — only [ReadPermissionRequired.isRefusal] counts.
bool anyReadRefused(Iterable<AsyncValue<Object?>> values) =>
    values.any((v) => v.hasError && ReadPermissionRequired.isRefusal(v.error!));

/// Issue #437: a **write** refused because the child has no active consent.
///
/// The routes gated by `requireConsent` (`geofences`, `rules`, the `controls` writes, the child
/// `PATCH`) answer `428 {error: parental_consent_required | consent_jurisdiction_mismatch, jurisdiction?}`.
/// Both are the parent's problem to fix, and they are different problems — re-give consent, or a
/// region mismatch — so two sentences rather than one "consent error".
///
/// Returns null when [error] is not a known consent refusal, so the caller keeps its own message for
/// everything else; a bare `428` with an unknown code stays **verbatim** through that fallback.
String? consentWriteError(AppLocalizations l10n, Object error) {
  if (error is! DioException) return null;
  if (error.response?.statusCode != 428) return null;
  final body = error.response?.data;
  final code = body is Map ? body['error'] : null;
  return switch (code) {
    'parental_consent_required' => l10n.readErrorConsentMissing,
    'consent_jurisdiction_mismatch' => l10n.readErrorConsentRegion,
    _ => childNotAvailableText(l10n, error),
  };
}

/// #1372: the server keeps this child closed for a reason that is not a missing consent.
///
/// The pack asks for a neutral screen, so neither sentence gives the reason, and neither may send the
/// parent to give consent again. Null when [error] is anything else.
String? childNotAvailableText(AppLocalizations l10n, Object error) {
  if (error is! DioException || error.response?.statusCode != 428) return null;
  final body = error.response?.data;
  return switch (body is Map ? body['error'] : null) {
    'not_yet_available' => l10n.childNotAvailableYet,
    'monitoring_ended' => l10n.childNoLongerAvailable,
    _ => null,
  };
}

/// #2484: the family's first device needs a free trial or a subscription. Null when [error] is anything else.
String? planNeededText(AppLocalizations l10n, Object error) {
  if (error is! DioException || error.response?.statusCode != 402) return null;
  final body = error.response?.data;
  return body is Map && body['error'] == 'plan_required' ? l10n.pairNeedsPlan : null;
}

/// ADR-0031: after a completed reset of two-step verification, the server answers some steps with `409` and
/// the time from which they work again. Null when [error] is anything else.
String? waitAfterResetText(AppLocalizations l10n, Object error) {
  if (error is! DioException || error.response?.statusCode != 409) return null;
  final body = error.response?.data;
  if (body is! Map || body['error'] != 'recent_two_step_reset') return null;
  final until = DateTime.tryParse('${body['retryAt']}');
  if (until == null) return null;
  // The next full minute, so the wait is over at the time shown.
  final minute = DateTime.fromMillisecondsSinceEpoch((until.millisecondsSinceEpoch / 60000).ceil() * 60000);
  final day = normalizeDigits(DateFormat.yMMMd(l10n.localeName).format(minute));
  final clock = phoneClockText(minute, localeName: l10n.localeName, use24Hour: phoneUses24HourNow());
  return l10n.waitAfterReset(firstStrongIsolate('$day $clock'));
}

/// Issue #437 A2: the region a consent refusal names, already mapped to the app's own label.
///
/// The server sends a code (`EU`); an Arabic sentence must not carry it. Null when the refusal is not a
/// region mismatch, so a caller can fall back to its own sentence.
String? consentRefusalRegionLabel(AppLocalizations l10n, Object error) {
  if (error is! DioException || error.response?.statusCode != 428) return null;
  final body = error.response?.data;
  if (body is! Map || body['error'] != 'consent_jurisdiction_mismatch') return null;
  final region = body['jurisdiction'];
  if (region is! String || region.isEmpty) return null;
  return regionLabel(l10n, region);
}

/// The app's own label for a region code (`EU` → "European Union").
///
/// The server stores and sends codes, and a sentence — Arabic especially — must
/// not carry one. An unrecognised code passes through unchanged rather than
/// becoming an empty string, so a region added on the server still reads as
/// something rather than nothing.
///
/// Extracted for issue #437 part B: the grant dialog names the region the new
/// record will carry, which is the same code-to-label mapping a refusal names.
String regionLabel(AppLocalizations l10n, String code) => switch (code) {
      'US' => l10n.regionUS,
      'EU' => l10n.regionEU,
      'UK' => l10n.regionUK,
      'OTHER' => l10n.regionOther,
      _ => code,
    };

/// Logs technical failure details for a developer, so raw exceptions, status codes, and Dio types never appear on
/// screen (R-ID-1). Only in a debug build: `debugPrint` alone also writes in a build from a store (osra#632, osra#633).
/// Callers never pass [debugBuild]; it is there for the test.
void logParentError(Object error, {bool debugBuild = kDebugMode}) {
  if (debugBuild) debugPrint('OSRA parent error: $error');
}

/// True when the server gave no verdict on the request: no answer at all, or an answer that says "not now"
/// (a server error, too many requests). Nothing it says about the sign-in can be read from it (osra#2243).
bool isUnansweredDioError(DioException error) {
  if (error.type == DioExceptionType.cancel) return false;
  final status = error.response?.statusCode;
  return status == null || status >= 500 || status == 429 || status == 408;
}

/// True when [error] looks like an offline socket, DNS, or timeout failure.
bool isNetworkDioError(DioException error) {
  if (error.type == DioExceptionType.connectionError ||
      error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.sendTimeout ||
      error.type == DioExceptionType.receiveTimeout) {
    return true;
  }
  final lower = '${error.message ?? ''} ${error.error ?? ''}'.toLowerCase();
  return lower.contains('socket') ||
      lower.contains('connection') ||
      lower.contains('network') ||
      lower.contains('timed out') ||
      lower.contains('timeout') ||
      lower.contains('failed host lookup');
}

/// The short line for a request the phone's own unlock window held back (#742): the parent closed it, or the
/// phone has no screen lock to ask for. Nothing was sent, so this is never about the connection, and it never
/// carries an identifier. Null when [error] is something else.
String? ownerPresenceErrorText(AppLocalizations l10n, Object error) {
  final refusal = error is DioException ? error.error : error;
  if (refusal is! OwnerPresenceRequired) return null;
  return refusal.result == OwnerPresence.unavailable
      ? l10n.ownerPresenceNoLockTitle
      : l10n.ownerPresenceCancelled;
}

/// Maps [error] to a plain localized sentence (R-ID-1): a refused unlock window, permission refusal,
/// consent refusal, network/timeout failure, rate limit (429), or [fallback].
String friendlyErrorText(
  AppLocalizations l10n,
  Object error,
  String Function() fallback,
) {
  final notConfirmed = ownerPresenceErrorText(l10n, error);
  if (notConfirmed != null) return notConfirmed;
  final refusal = error is DioException ? ReadPermissionRequired.from(error) : null;
  if (refusal != null) return l10n.readPermissionRequired;
  final consent = consentWriteError(l10n, error);
  if (consent != null) return consent;
  final wait = waitAfterResetText(l10n, error);
  if (wait != null) return wait;
  logParentError(error);
  if (error is DioException) {
    if (isNetworkDioError(error)) return l10n.errorNoConnection;
    if (error.response?.statusCode == 429) return l10n.mfaTooManyAttempts;
  }
  return fallback();
}

/// Maps a rules/settings save failure to a plain localized sentence (U43, R-ID-1):
/// offline transport errors show [AppLocalizations.saveFailed] ("check your connection"),
/// while server refusals / non-network failures show [AppLocalizations.saveFailedServer]
/// so server errors are never blamed on the parent's connection.
String saveErrorText(AppLocalizations l10n, Object error) {
  final notConfirmed = ownerPresenceErrorText(l10n, error);
  if (notConfirmed != null) return notConfirmed;
  final refusal = error is DioException ? ReadPermissionRequired.from(error) : null;
  if (refusal != null) return l10n.readPermissionRequired;
  final consent = consentWriteError(l10n, error);
  if (consent != null) return consent;
  // #801: the rules save can be refused for one reason the parent can act on, and the API names it with a
  // typed body. Answer it with the Bureaus' sentence, before the generic line, and never with the body's text.
  final overlap = scheduleOverlapText(l10n, error);
  if (overlap != null) return overlap;
  logParentError(error);
  if (error is DioException && isNetworkDioError(error)) {
    return l10n.saveFailed;
  }
  if (error is DioException && error.response?.statusCode == 429) {
    return l10n.mfaTooManyAttempts;
  }
  return l10n.saveFailedServer;
}

/// #801: bedtime overlapping school hours, in the parent's words.
///
/// The API refuses the write with `400 { error: "schedule_overlap", windows: { bedtime: …, schoolHours:
/// { start, end, days: [1..7] } } }` (`services/api/src/routes/rules.ts`). The screen used to print that
/// body's raw text, which reads as a machine fault and offers "set allowOverlap: true" to a parent. The
/// sentence and the day-list shape are the Bureaus' (#604 `6855810357`); nothing here authors copy.
///
/// Null when the body is not that refusal, or names no day: a fallback sentence is better than a message
/// with an empty bracket.
String? scheduleOverlapText(AppLocalizations l10n, Object error) {
  if (error is! DioException) return null;
  final data = error.response?.data;
  if (data is! Map || data['error'] != 'schedule_overlap') return null;
  final windows = data['windows'];
  final schoolHours = windows is Map ? windows['schoolHours'] : null;
  final rawDays = schoolHours is Map ? schoolHours['days'] : null;
  final days = rawDays is List
      ? [
          for (final day in rawDays)
            if (day is num && day >= 1 && day <= 7) day.toInt(),
        ]
      : const <int>[];
  if (days.isEmpty) return null;
  return l10n.scheduleOverlapSchool(l10n.schoolDaysList(days));
}

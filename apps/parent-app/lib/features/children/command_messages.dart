import 'package:dio/dio.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../theme/app_tokens.dart';

const resetPinCommand = 'reset_pin';

/// #1108: what a parent can be told about one PIN reset.
enum ResetPinState { waiting, changed, failed, notDelivered, unconfirmed, replaced }

/// A replaced request says so whatever happened to it: a late confirmation belongs to that request alone and must
/// never read as the newer one having worked.
ResetPinState resetPinStateOf(DeviceCommand command) =>
    command.supersededAt != null || command.isReplacedByNewerCommand
        ? ResetPinState.replaced
        : switch (command.status) {
            'acked' => ResetPinState.changed,
            'failed' => ResetPinState.failed,
            'expired' => ResetPinState.notDelivered,
            'unconfirmed' => ResetPinState.unconfirmed,
            _ => ResetPinState.waiting,
          };

/// The state of one command in the parent's words. A PIN reset has its own: "delivered" would not say whether the
/// PIN changed, which is the only thing the parent wants to know.
String commandStatusText(AppLocalizations l10n, DeviceCommand command) {
  if (command.type == resetPinCommand) {
    return switch (resetPinStateOf(command)) {
      ResetPinState.waiting => l10n.resetPinWaiting,
      ResetPinState.changed => l10n.resetPinChanged,
      ResetPinState.failed => l10n.statusFailed,
      ResetPinState.notDelivered => l10n.resetPinNotDelivered,
      ResetPinState.unconfirmed => l10n.resetPinUnconfirmed,
      ResetPinState.replaced => l10n.resetPinReplaced,
    };
  }
  if (command.isReplacedByNewerCommand) return l10n.commandReplacedByNewer;
  return l10n.commandStatus(command.status);
}

IconData commandStatusIcon(String status) => switch (status) {
      'acked' => Icons.check_circle,
      'delivered' => Icons.cloud_done,
      'failed' => Icons.error,
      'expired' => Icons.history_toggle_off,
      'unconfirmed' => Icons.help_outline,
      _ => Icons.schedule,
    };

/// #935 / UI/UX Bureau contrast fix: use [AppTokens] text-safe semantic foregrounds
/// (>= 4.5:1 WCAG AA against light/dark card surfaces) instead of raw Material shades.
Color commandStatusColor(BuildContext context, String status) {
  final tokens = context.tokens;
  return switch (status) {
    'acked' => tokens.ok,
    'delivered' => tokens.severityInfoText,
    'failed' => tokens.danger,
    'expired' => tokens.onSurfaceVariant,
    _ => tokens.warn,
  };
}

/// [commandStatusIcon] for one command: a replaced command never wears an error or late confirmation icon.
IconData commandIcon(DeviceCommand command) =>
    command.supersededAt != null || command.isReplacedByNewerCommand
        ? Icons.sync_alt
        : commandStatusIcon(command.status);

Color commandColor(BuildContext context, DeviceCommand command) =>
    command.supersededAt != null || command.isReplacedByNewerCommand
        ? context.tokens.onSurfaceVariant
        : commandStatusColor(context, command.status);

/// Issue #231: the parent-facing text for a refused command, in one place.
///
/// The reason vocabulary belongs to the agent (`background_location_missing`,
/// `lock_screen_unavailable`, `web_filter_not_set_up`, `unsupported_command`,
/// `invalid_payload`, …), so an unknown code falls back to the raw string rather than a vague
/// "failed" the parent cannot act on. `unlock`/`resume` have no reason: they are always acked
/// `ok`, with `detail.screen = dismissed|not_showing` (issue #233 review).
///
/// Two paths reach here and they must read the same:
/// - the **immediate** refusal, `POST /v1/devices/:id/command` → `{status:"failed", reason}`;
/// - the **device-side** refusal, which arrives later as an ack and is read from the command
///   row's `result.reason` ([DeviceCommand.refusalReason]).
String commandRefusalText(
  AppLocalizations l10n,
  String commandType,
  String deviceModel,
  Object? reason, {
  String? devicePlatform,
}) {
  final type = l10n.commandType(commandType);
  return switch (reason) {
    'background_location_missing' => l10n.commandRefusedBackgroundLocation(type, deviceModel),
    'location_permission_missing' => l10n.commandRefusedLocationPermission(type, deviceModel),
    'location_services_disabled' => l10n.commandRefusedLocationServicesDisabled(type, deviceModel),
    'lock_screen_unavailable' => switch (devicePlatform) {
        'ios' => l10n.commandRefusedLockScreenIos,
        'android' => l10n.commandRefusedLockScreen,
        _ => l10n.commandRefusedLockScreenUnknownDevice,
      },
    'web_filter_not_set_up' => l10n.commandRefusedWebFilter,
    // #234: the filter is consented and prepared but the sinkhole never came up, which is a different
    // instruction for the parent ("open the app there") from "consent is missing".
    'web_filter_start_failed' => l10n.commandRefusedWebFilterStart,
    'unsupported_command' => l10n.commandRefusedUnsupportedCommand,
    // ADR-0034 decision 3: `not_supported` means the build or platform cannot do the feature at
    // all — not a fault, and not something the parent can fix by asking the child to open the app.
    // Today it reaches the parent only as a **device-side** ack (the iOS agent, #397), which child
    // detail and history already render here; the server-side up-front refusal arrives with
    // ADR-0034 PRs 2–3, and the map branch below is ready for it.
    'not_supported' => l10n.commandRefusedNotSupported(type, deviceModel),
    'unsupported_os' => l10n.commandRefusedRingUnsupportedOs,
    'alarm_permission_denied' => l10n.commandRefusedRingAlarmPermission(deviceModel),
    'invalid_payload' => l10n.commandRefusedInvalidPayload,
    // #1108: each of these leaves the PIN on the phone as it was.
    'command_expired' => l10n.commandRefusedPinExpired,
    'command_outdated' ||
    'invalid_command' ||
    'invalid_pin_hash' ||
    'pin_write_failed' =>
      l10n.commandRefusedPinNotChanged,
    _ => l10n.commandFailed,
  };
}

/// Issue #434: the text for a command refused by an **HTTP error** rather than by a `200` with a
/// `reason`. The body's `error` field is a different vocabulary from the agent's reason.
///
/// The keys are the shapes the routes actually send, checked against `services/api/src`:
/// - `403 { error: "permission_required", permission }` from `requirePermission(...)`, detected by
///   [ReadPermissionRequired.from] so the shape is decided in one place (#434 review);
/// - `429` from `@fastify/rate-limit`, whose body is Fastify's own (`error: "Too Many Requests"`), so
///   the status code is the key — the strings `rate_limited`/`too_many_requests` never arrive here;
/// - otherwise a **reason** the agent would have used, rendered by [commandRefusalText] so one cause
///   keeps one sentence whichever path refused;
/// - and anything else **verbatim**, because hiding an unknown code behind a generic "failed" is the
///   same mistake as reporting a refused command as queued — it removes the only clue anyone has.
String commandErrorText(
  AppLocalizations l10n,
  String commandType,
  String deviceModel,
  Object error, {
  String? devicePlatform,
}) {
  final type = l10n.commandType(commandType);
  if (error is DioException) {
    // The permission is deliberately not named: a guardian does not know the invite vocabulary, and
    // `devices` in an Arabic sentence reads as a bug (`readPermissionRequired`'s reasoning).
    if (ReadPermissionRequired.from(error) != null) return l10n.commandErrorForbidden(type, deviceModel);
    if (error.response?.statusCode == 429) return l10n.commandErrorRateLimited(type, deviceModel);
    // #434 follow-up: an enforcement command is refused with `428` when consent is gone. Two shapes,
    // two problems for the parent — re-give consent, or fix the region — so two sentences, keyed on
    // the body's `error` and not on the status alone (a bare 428 without a code stays verbatim).
    if (error.response?.statusCode == 428) {
      final body = error.response?.data;
      final code = body is Map ? body['error'] : null;
      if (code == 'parental_consent_required') return l10n.commandErrorConsentWithdrawn(type, deviceModel);
      if (code == 'consent_jurisdiction_mismatch') {
        return l10n.commandErrorJurisdictionMismatch(type, deviceModel);
      }
    }
  }
  final body = error is DioException ? error.response?.data : null;
  final code = body is Map ? body['error'] : (error is DioException ? null : error);
  if (code != null) {
    final mapped = commandRefusalText(
      l10n, commandType, deviceModel, code, devicePlatform: devicePlatform,
    );
    if (mapped != l10n.commandFailed) return mapped;
  }
  return friendlyErrorText(l10n, error, () => l10n.commandFailed);
}

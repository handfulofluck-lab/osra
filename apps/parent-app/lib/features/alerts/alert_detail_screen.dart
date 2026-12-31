import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../core/session_scope.dart';
import '../../l10n/l10n.dart';
import '../social/social_direction.dart';
import '../../providers/family_provider.dart';
import '../../providers/social_provider.dart';
import '../../push/app_read_alerts.dart';
import '../../push/restart_alert_text.dart';
import '../../push/sos_fix_text.dart';
import '../../push/sos_pressed_text.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/english_text.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';
import '../children/pin_opening_notice.dart' show pinOpenUntilText;
import '../children/phone_setup_section.dart';
import '../coach/coach_card_section.dart';
import '../coach/coach_content.dart';
import '../map/family_map_screen.dart'
    show FamilyMapScreen, MapFocus, mapAvailableProvider;
import '../rules/app_picker.dart' show AppIconBadge;
import '../children/computer_zone_question.dart';
import '../settings/timezone_catalog.dart' show formatTimezoneLabel;
import '../social/social_screen.dart' show socialAppIcon, socialAppLabel;
import '../social/social_vote_controls.dart';
import '../social/chat_identity_uncertainty.dart';
import '../../widgets/time_entry.dart' show phoneClockLabel;
import 'access_request_actions.dart';
import 'after_restore_text.dart';
import 'alert_safety_notes.dart';
import 'alert_acknowledge_button.dart';
import 'alert_review.dart';
import 'alert_detail_p15.dart';
import 'alerts_screen.dart' show formatAlertDetailTime;
import 'app_alert_presentation.dart';
import 'blocked_attempt_text.dart';
import 'late_crossing_text.dart';
import 'new_app_actions.dart';
import 'search_alert_words_section.dart';
import 'time_request_actions.dart';
import 'sos_alert_actions.dart';
import 'suggestive_site_action.dart';

/// Formats an explicit `app_uninstalled` tamper alert body using Bureau-reviewed l10n keys
/// with bidi isolation around `childName` and `model`. Returns `null` if required params are missing.
String? formatAppUninstalledBody(
  Alert alert, {
  required AppLocalizations l10n,
}) {
  if (alert.metadata['bodyKey'] != 'alertBodyAppUninstalled' &&
      alert.metadata['type'] != 'app_uninstalled') {
    return null;
  }
  final rawParams = alert.metadata['bodyParams'];
  final params = rawParams is Map
      ? Map<String, dynamic>.from(rawParams)
      : <String, dynamic>{};
  final childName = params['childName'] is String ? (params['childName'] as String).trim() : '';
  final model = (params['model'] is String
          ? (params['model'] as String).trim()
          : alert.metadata['model']?.toString().trim()) ??
      '';
  if (childName.isEmpty || model.isEmpty) return null;
  return l10n.alertBodyAppUninstalled(firstStrongIsolate(childName), isolateDeviceLabel(model));
}

/// Localized title for a `#1129` family-level `child_deleted` alert.
String formatChildDeletedAlertTitle(
  Alert alert,
  AppLocalizations l10n, {
  required bool isEnglish,
}) {
  final rawParams = alert.metadata['bodyParams'];
  final child = rawParams is Map && rawParams['child'] is String
      ? (rawParams['child'] as String).trim()
      : '';
  if (child.isNotEmpty) {
    return l10n.alertTitleChildDeleted(firstStrongIsolate(child));
  }
  return isEnglish && alert.title.trim().isNotEmpty
      ? alert.title
      : l10n.alertCategoryChildDeleted;
}

/// The label an app alert carries, or `""` when there is none worth showing.
///
/// #1066 E (Neon, adcfca98 finding 2): `PackageManager.getApplicationLabel` returns the package id for an APK
/// with no label, and older agents fell back to it on any error — so an `appName` equal to the package id is
/// treated as absent here too. The Bureau's `{app}` is the label or the NoName sentence, never the id.
String alertAppLabel(Alert alert) {
  final raw = alert.metadata['appName'];
  final label = raw is String ? raw.trim() : '';
  if (label.isEmpty) return '';
  final packageId = alert.metadata['packageId']?.toString().trim() ?? '';
  return label.toLowerCase() == packageId.toLowerCase() ? '' : label;
}

/// `{app} was opened for the first time on {child}'s phone.`, or the Bureau's NoName line.
///
/// The named sentence needs both the app and the child: `{child}` is the parent app's family data, so a child
/// it cannot name yet takes NoName rather than reading "on your child's phone" inside the named sentence.
String appFirstUsedBody(AppLocalizations l10n, String app, String? childName) {
  final who = childName?.trim() ?? '';
  if (app.trim().isEmpty || who.isEmpty) return l10n.alertBodyAppFirstUsedNoName;
  return l10n.alertBodyAppFirstUsed(firstStrongIsolate(app.trim()), firstStrongIsolate(who));
}

/// `{app} was installed on {child}'s phone.`, or the Bureau's NoName line — same fallbacks as first use.
String appInstalledBody(AppLocalizations l10n, String app, String? childName) {
  final who = childName?.trim() ?? '';
  if (app.trim().isEmpty || who.isEmpty) return l10n.alertBodyInstallNoName;
  return l10n.alertBodyAppInstalled(firstStrongIsolate(app.trim()), firstStrongIsolate(who));
}

/// Whether [body], the text shown for [alert], is the server's English because this app doesn't know the alert's text yet.
bool isAlertTextOnlyInEnglish(Alert alert, String body, String localeName) =>
    !localeName.startsWith('en') &&
    alert.category != 'ring' &&
    alert.metadata['bodyKey'] is String &&
    body.trim().isNotEmpty &&
    body == alert.body;

/// Shared per-category localized body formatter used by both [AlertsScreen] and
/// [AlertDetailScreen] so notification-opened details stay consistent with the feed dialog.
String formatGeneralAlertBody(
  Alert alert, {
  required AppLocalizations l10n,
  required String localeName,
  bool use24Hour = true,
  DateTime? now,
  String? childName,
  bool viewerIsOwner = false,
}) {
  final isEnglish = localeName.startsWith('en');
  if (alert.category == 'ring') {
    return alertBodyFor(alert, l10n);
  }
  if (alert.category == 'sos') {
    return '';
  }
  if (alert.category == suggestiveSiteCategory) {
    return formatSuggestiveSiteBody(alert, l10n, childName: childName);
  }
  if (alert.category == 'web_threat') {
    // The filter sees that the device asked for the address, not that a person opened the page. The words are
    // the app's own in every language, so a stored alert and an older child app read the same.
    // OSRA for Windows sends the site as `host`, the phones as `domain`.
    final site = [alert.metadata['domain'], alert.metadata['host']]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => '');
    if (site.isNotEmpty) return l10n.alertBodyWebThreatNamed(ltrIsolate(site));
    // The server marks an alert whose site name it had and deleted. Age alone would not tell it apart from an old
    // alert of a server that never kept names.
    // It marks separately that this parent's access doesn't include the name. A deleted name comes first, because
    // more access would not bring it back.
    final missing = alert.metadata['siteNameDeleted'] == true
        ? l10n.blockedSiteNameDeleted
        : alert.metadata[siteNameWithheldKey] == true
            ? l10n.blockedSiteNameWithheld
            : l10n.blockedSiteNamesNotCollected;
    return '${l10n.alertBodyWebThreat}\n$missing';
  }
  if (alert.category == 'device_restarted') {
    return RestartAlertText.tryFormat(
          alert,
          l10n: l10n,
          localeName: localeName,
          use24Hour: use24Hour,
          now: now,
        ) ??
        (isEnglish ? alert.body : '');
  }
  final rawParams = alert.metadata['bodyParams'];
  final params = rawParams is Map
      ? Map<String, dynamic>.from(rawParams)
      : <String, dynamic>{};
  final bodyKey = alert.metadata['bodyKey'];
  String stringParam(String name) {
    final value = params[name];
    return value is String ? value.trim() : '';
  }

  int? positiveIntParam(String name) {
    final value = params[name];
    if (value is num && value.isFinite && value > 0 && value == value.roundToDouble()) {
      return value.toInt();
    }
    return null;
  }

  const parameterizedNonEnglishFailClosed = <String>{
    'alertBodySetupCompleted',
    'alertBodySetupIncomplete',
    'alertBodyPermissionMissing',
    'alertBodyDataCleared',
    'alertBodyAppUninstalled',
    'alertBodyLockScreenMissing',
    'alertBodyLockScreenMissingAt',
    'alertBodyLockScreenWasMissing',
    'alertBodyChildDeleted',
    'alertBodyChildDeletedNoName',
    'alertBodyProtectionEnded',
    'alertBodyConsentWithdrawn',
    'alertBodyConsentWithdrawnNoName',
    'alertBodyTimeZoneEnded',
    'alertBodyTimeZoneCheck',
    'alertBodyComputerZone',
    'alertBodyProtectionOnAgain',
    'alertBodyDeviceReplaced',
    'alertBodyDeviceSilent',
    'alertBodyGeofenceEnter',
    'alertBodyGeofenceExit',
    'alertBodySocialConcern',
    'alertBodyDeviceRestarted',
    'alertBodyUpdateDeclined',
    'alertBodyUpdateOverdue',
    'alertBodyUnpairedByParentPin',
    'alertBodyParentPinSet',
    'alertBodyPreciseLocationOff',
    'alertBodyDevicePinReset',
    'alertBodyDevicePinResetRefused',
    'alertBodyUnlockedByParentPin',
  };

  String fallback() => isEnglish || !parameterizedNonEnglishFailClosed.contains(bodyKey)
      ? alert.body
      : '';
  switch (bodyKey) {
    case 'alertBodySetupCompleted':
      final childName = stringParam('childName');
      if (childName.isNotEmpty)
        return l10n.alertBodySetupCompleted(firstStrongIsolate(childName));
    case 'alertBodySetupIncomplete':
      final childName = stringParam('childName');
      if (childName.isEmpty) break;
      final isolatedName = firstStrongIsolate(childName);
      final count = positiveIntParam('count');
      if (count == null)
        return l10n.alertBodySetupIncompleteGeneric(isolatedName);
      final rawMissing = alert.metadata['missing'];
      late final String steps;
      if (rawMissing is List) {
        if (rawMissing.isEmpty ||
            rawMissing.any((grant) => grant is! String || grant.isEmpty)) {
          return l10n.alertBodySetupIncompleteGeneric(isolatedName);
        }
        steps = rawMissing
            .map((grant) => PhoneSetupSection.grantLabel(l10n, grant as String))
            .join(l10n.listSeparator);
      } else {
        final rawSteps = params['steps'];
        if (!isEnglish || rawSteps is! String || rawSteps.isEmpty) {
          return l10n.alertBodySetupIncompleteGeneric(isolatedName);
        }
        steps = rawSteps;
      }
      return l10n.alertBodySetupIncomplete(isolatedName, count, ': $steps');
    case 'alertBodyPermissionMissing':
      final childName = stringParam('childName');
      final rawMissing = alert.metadata['missing'];
      if (childName.isNotEmpty &&
          rawMissing is List &&
          rawMissing.isNotEmpty &&
          rawMissing.every((grant) => grant is String && grant.isNotEmpty)) {
        return l10n.alertBodyPermissionMissing(
          firstStrongIsolate(childName),
          rawMissing
              .map((grant) => PhoneSetupSection.grantLabel(l10n, grant as String))
              .join(l10n.listSeparator),
        );
      }
    // Sent by the child's phone or computer in English only; the parent reads their own language.
    case 'alertBodyPhoneBlockedScreen':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'miui_launch_blocked':
      return l10n.alertBodyPhoneBlockedScreen;
    case 'alertBodyComputerPartNotStarted':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'tray_pipe_create_failed':
      return l10n.alertBodyComputerPartNotStarted;
    case 'alertBodyComputerLocked':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'tray_offline_fallback':
      return l10n.alertBodyComputerLocked;
    case 'alertBodyRestrictionNotSaved':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'restriction_store_write_failed':
      return l10n.alertBodyRestrictionNotSaved;
    case 'alertBodyPinPaused':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'parent_pin_count_reset':
      return l10n.alertBodyPinPaused;
    case 'alertBodyDataCleared':
      final model = stringParam('model');
      if (model.isNotEmpty) return l10n.alertBodyDataCleared(isolateDeviceLabel(model));
    case 'alertBodyAppUninstalled':
      final formatted = formatAppUninstalledBody(alert, l10n: l10n);
      if (formatted != null) return formatted;
    case 'alertBodyLockScreenMissing':
      final model = stringParam('model');
      if (model.isNotEmpty) return l10n.alertBodyLockScreenMissing(isolateDeviceLabel(model));
    case 'alertBodyLockScreenMissingAt':
    case 'alertBodyLockScreenWasMissing':
      final model = stringParam('model');
      final missingAt = DateTime.tryParse(stringParam('missingAt'));
      if (model.isNotEmpty) {
        return missingAt == null
            ? l10n.alertBodyLockScreenWasMissing(isolateDeviceLabel(model))
            : l10n.alertBodyLockScreenMissingAt(isolateDeviceLabel(model),
                formatAlertDetailTime(missingAt, l10n: l10n, localeName: localeName, now: now));
      }
    case 'alertBodyProtectionRemovedForUninstall':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'protection_removed_for_uninstall':
      return l10n.alertBodyProtectionRemovedForUninstall;
    case 'alertBodyUnpairedByParentPin':
      final childName = stringParam('childName');
      if (childName.isNotEmpty) {
        return l10n.alertBodyUnpairedByParentPin(firstStrongIsolate(childName));
      }
    case 'alertBodyParentPinSet':
      final childName = stringParam('childName');
      if (childName.isNotEmpty) return l10n.alertBodyParentPinSet(firstStrongIsolate(childName));
    case 'alertBodyPreciseLocationOff':
      final childName = stringParam('childName');
      if (childName.isNotEmpty) return l10n.alertBodyPreciseLocationOff(firstStrongIsolate(childName));
    case 'alertBodyUnlockedByParentPin':
      final model = stringParam('model');
      if (model.isNotEmpty) return l10n.alertBodyUnlockedByParentPin(isolateDeviceLabel(model));
    case 'alertBodyLocationDisabled':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'location_disabled':
      return l10n.alertBodyLocationDisabled;
    case 'alertBodyLocationRestored':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'location_restored':
      return l10n.alertBodyLocationRestored;
    case 'alertBodyAccessibilityRestored':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'accessibility_restored':
      return l10n.alertBodyAccessibilityRestored;
    // #1707: the child phone sends an English fallback sentence; the parent reads their own language.
    case 'alertBodyBatteryExemptionLost':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'battery_exemption_lost':
      // ADR-0098: only a phone that has the page with the steps says so; every other one gets the general sentence.
      return alert.metadata['finishSetup'] == 'true'
          ? l10n.alertBodyBatteryExemptionLostSteps
          : l10n.alertBodyBatteryExemptionLost;
    case 'alertBodyBatterySettingOpened':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'battery_setting_opened':
      return alert.metadata['adminOnAgainAt'] == null
          ? l10n.alertBodyBatterySettingOpened
          : l10n.alertBodyBatterySettingOpenedAdminOn;
    case 'alertBodyNotificationsOff':
    case null when alert.category == 'tamper' &&
        alert.metadata['type'] == 'notifications_off':
      return l10n.alertBodyNotificationsOff;
    case 'alertBodyChildDeleted':
      final who = stringParam('who');
      final child = stringParam('child');
      if (who.isNotEmpty && child.isNotEmpty) {
        return l10n.alertBodyChildDeleted(
          firstStrongIsolate(who),
          firstStrongIsolate(child),
        );
      }
    case 'alertBodyChildDeletedNoName':
      final who = stringParam('who');
      if (who.isNotEmpty) return l10n.alertBodyChildDeletedNoName(firstStrongIsolate(who));
    case 'alertBodyProtectionEnded':
      final who = stringParam('who');
      final child = stringParam('child');
      if (who.isNotEmpty && child.isNotEmpty) {
        return l10n.alertBodyProtectionEnded(firstStrongIsolate(who), firstStrongIsolate(child));
      }
    case 'alertBodyConsentWithdrawn':
      final who = stringParam('who');
      final child = stringParam('childName');
      if (who.isNotEmpty && child.isNotEmpty) {
        return l10n.alertBodyConsentWithdrawn(firstStrongIsolate(who), firstStrongIsolate(child));
      }
    case 'alertBodyConsentWithdrawnNoName':
      final child = stringParam('childName');
      if (child.isNotEmpty) return l10n.alertBodyConsentWithdrawnNoName(firstStrongIsolate(child));
    case 'alertBodyTimeZoneEnded':
      final child = stringParam('child');
      if (child.isNotEmpty) return l10n.alertBodyTimeZoneEnded(firstStrongIsolate(child));
    case 'alertBodyProtectionOnAgain':
      final child = stringParam('child');
      if (child.isNotEmpty) return l10n.alertBodyProtectionOnAgain(firstStrongIsolate(child));
    case 'alertBodyTimeZoneCheck':
      final child = stringParam('child');
      final zone = stringParam('zone');
      if (child.isNotEmpty) {
        // Only the owner can answer, so only the owner reads the question.
        return viewerIsOwner && zone.isNotEmpty
            ? l10n.alertBodyTimeZoneCheckOwner(
                firstStrongIsolate(formatTimezoneLabel(zone, languageCode: localeName.split('_').first)),
                firstStrongIsolate(child))
            : l10n.alertBodyTimeZoneCheck(firstStrongIsolate(child));
      }
    case 'alertBodyComputerZone':
      final newZone = stringParam('newZone');
      final oldZone = stringParam('oldZone');
      if (newZone.isNotEmpty && oldZone.isNotEmpty) {
        final language = localeName.split('_').first;
        int? offset(String name) => params[name] is int ? params[name] as int : null;
        return l10n.alertBodyComputerZone(computerZoneName(newZone, language, offset('newOffset')),
            computerZoneName(oldZone, language, offset('oldOffset')));
      }
    case 'alertBodySearchFlagged':
      final engine = stringParam('engine');
      if (engine.isNotEmpty) {
        final normalizedEngine = engine.trim().toLowerCase();
        if (normalizedEngine == 'in_app') {
          return l10n.alertBodySearchFlaggedInApp;
        }
        if (normalizedEngine == 'google_app') {
          return l10n.alertBodySearchFlaggedGoogleApp;
        }
        if (normalizedEngine == 'web') {
          return l10n.alertBodySearchFlaggedBrowser;
        }
        return l10n.alertBodySearchFlagged(
          firstStrongIsolate(formatSearchEngineLabel(engine, l10n)),
        );
      }
    case 'alertBodyWebThreat':
      return l10n.alertBodyWebThreat;
    case 'alertBodyHelplineVisit':
      final service = stringParam('service');
      if (service.isNotEmpty) {
        return l10n.alertBodyHelplineVisit(firstStrongIsolate(service));
      }
      return l10n.alertBodyHelplineVisitNoName;
    case 'alertBodyHelplineVisitNoName':
    case null when alert.category == 'helpline_visit':
      return l10n.alertBodyHelplineVisitNoName;
    case 'alertBodyAppBlocked':
      return l10n.alertBodyAppBlocked;
    case 'alertBodyScreenTimeExceeded':
      return l10n.alertBodyScreenTimeExceeded;
    case 'alertBodyGeofenceGeneric':
      return l10n.alertBodyGeofenceGeneric;
    case 'alertBodySos':
      return l10n.alertBodySos;
    case 'alertBodyAiConcern':
      return l10n.alertBodyAiConcern;
    case 'alertBodyCyberbullying':
      return l10n.alertBodyCyberbullying;
    case 'alertBodySelfHarm':
      return l10n.alertBodySelfHarm;
    case 'alertBodyGrooming':
      return l10n.alertBodyGrooming;
    case 'alertBodyTamper':
      return l10n.alertBodyTamper;
    case 'alertBodyAgentUpdated':
      return l10n.agentUpdatedBody(alert.metadata['build']);
    // #1108: every parent is told, the one who sent it included.
    case 'alertBodyDevicePinReset' || 'alertBodyDevicePinResetRefused':
      final who = stringParam('who');
      final device = stringParam('device');
      if (who.isNotEmpty && device.isNotEmpty) {
        final by = firstStrongIsolate(who);
        final phone = ltrIsolate(device);
        return bodyKey == 'alertBodyDevicePinReset'
            ? l10n.alertBodyDevicePinReset(by, phone)
            : l10n.alertBodyDevicePinResetRefused(by, phone);
      }
    case 'alertBodyAfterRestoreCheckSettings':
      final afterRestore = afterRestoreBody(params, l10n, localeName, use24Hour: use24Hour);
      if (afterRestore != null) return afterRestore;
    case 'alertBodyDeviceReplaced':
      final newModel = stringParam('newModel');
      if (newModel.isNotEmpty) {
        return l10n.alertBodyDeviceReplaced(ltrIsolate(newModel));
      }
    case 'alertBodyVpnDetected':
      return l10n.alertBodyVpnDetected;
    // #1066 B+E: both app alerts name the app and, when the family snapshot has the child, whose
    // phone it was. The Bureau's NoName line is the fallback for a missing app label (its stated
    // rule) and for a child the parent app cannot name yet, so a row is never blank in a non-English
    // locale rather than leaking the agent's English sentence.
    case 'alertBodyAppFirstUsed':
      return appFirstUsedBody(l10n, stringParam('app'), childName);
    case 'alertBodyAppFirstUsedNoName':
      return l10n.alertBodyAppFirstUsedNoName;
    case 'alertBodyAppInstalled':
      return appInstalledBody(l10n, stringParam('app'), childName);
    case 'alertBodyInstallNoName':
      return l10n.alertBodyInstallNoName;
    // #1066 E blocker (Neon, adcfca98 finding 1): the server now owns the key, but rows written before it
    // did — and rows from an older API — carry no `bodyKey` at all. Those are localized from the category and
    // the label the producer sent, so a stored first-use or install alert is never raw agent English.
    case null when alert.category == 'app_first_used':
      return appFirstUsedBody(l10n, alertAppLabel(alert), childName);
    case null when alert.category == 'install_request':
      return appInstalledBody(l10n, alertAppLabel(alert), childName);
    // #1646 arrived on main while this branch was open. Its locals are named apart from this function's
    // `childName` parameter on purpose: a shadowing local reads as the same thing and is not.
    case 'alertBodyUpdateDeclined':
      final declinedChild = stringParam('childName');
      if (declinedChild.isNotEmpty) {
        return l10n.alertBodyUpdateDeclined(firstStrongIsolate(declinedChild));
      }
    case 'alertBodyUpdateOverdue':
      final overdueChild = stringParam('childName');
      if (overdueChild.isNotEmpty) {
        return l10n.alertBodyUpdateOverdue(firstStrongIsolate(overdueChild));
      }
    case 'alertBodyUpdateBlocked':
    case null when alert.category == 'update_declined' &&
        alert.metadata['type'] == 'update_blocked':
      return l10n.blockedUpdateBody(
        alert.metadata['reason'],
        targetBuild: alert.metadata['targetBuild'],
      );
    case 'alertBodyUnknownContact':
      return l10n.alertBodyUnknownContact;
    case 'alertBodyRingGeneric':
      return l10n.alertBodyRingGeneric;
    case 'alertBodyGeneric':
      return l10n.alertBodyGeneric;
    case 'alertBodyDeviceSilent':
      final model = stringParam('model');
      final minutes = positiveIntParam('minutes');
      if (model.isNotEmpty && minutes != null) {
        return l10n.alertBodyDeviceSilent(ltrIsolate(model), minutes);
      }
    case 'alertBodyGeofenceEnter':
      final label = stringParam('label');
      if (label.isNotEmpty) {
        return l10n.alertBodyGeofenceEnter(firstStrongIsolate(label));
      }
    case 'alertBodyGeofenceExit':
      final label = stringParam('label');
      if (label.isNotEmpty) {
        return l10n.alertBodyGeofenceExit(firstStrongIsolate(label));
      }
    case 'alertBodySocialConcern':
      final app = stringParam('app');
      final secondCopy = params['secondCopy'] == true;
      if (app.isNotEmpty) {
        return l10n.alertBodySocialConcern(
          firstStrongIsolate(socialAppLabel(app, l10n, secondCopy)),
        );
      }
    case 'alertBodyYouTubeFlagged':
      return l10n.alertBodyYouTubeFlagged;
    case 'alertBodyDeviceRestarted':
      final model = stringParam('model');
      if (model.isNotEmpty) {
        return l10n.alertBodyDeviceRestarted(ltrIsolate(model));
      }
  }
  return fallback();
}

/// Whether [category] uses the dedicated #972 full-screen social alert detail route.
bool isSocialAlertCategory(String category) =>
    category == 'social_concern' || category == 'gaming_chat';

String? socialVoteEventId(Alert alert) {
  const eligibleCategories = {
    'social_concern',
    'gaming_chat',
    'ai_concern',
    'cyberbullying',
    'self_harm',
    'grooming',
  };
  if (!eligibleCategories.contains(alert.category)) return null;
  final eventId =
      alert.metadata['latestSourceEventId']?.toString().trim() ?? '';
  return eventId.isEmpty ? null : eventId;
}

/// The message an answer on [alert]'s screen is about, or null when the parent cannot answer now.
///
/// It is always the newest flagged message, and only once that very message is loaded and readable: an
/// answer must never land on a message other than the one on the screen.
String? answerableEventId(
    Alert alert, AsyncValue<List<SocialConcernEvent>> events) {
  final eventId = socialVoteEventId(alert);
  if (eventId == null || events.hasError) return null;
  final loaded = events.valueOrNull ?? const <SocialConcernEvent>[];
  return loaded.any((e) => e.id == eventId && e.preview.isNotEmpty)
      ? eventId
      : null;
}

/// Availability of the encrypted Social activity preview for a social alert.
enum SocialPreviewAvailability {
  /// Guardian is authorized and at least one matching event exists (or is still loading).
  available,

  /// Guardian account lacks the `social` permission (`403 permission_required`).
  noPermission,

  /// Vault query succeeded, but no matching encrypted preview is stored or it has expired.
  expired,

  /// Transient network, timeout, or server failure while checking the Social preview endpoint.
  transientError,
}

/// The sentence "Recorded by OSRA …" with the date and time of [formatAlertDetailTime], so that the list, the opened
/// alert and a late notification all write the same date (osra#2088).
///
/// #1575: server creation timestamps (`Alert.createdAt` / `SocialEvent.createdAt`) represent when
/// OSRA recorded the event, not when a message was originally sent, so [sent] defaults to `false`
/// (`alertDetailRecorded`). Pass `sent: true` only for child-initiated requests (`time_request`,
/// `access_request`) where `createdAt` genuinely reflects when the child sent the request.
String formatAlertLocalTime(
  DateTime at, {
  required AppLocalizations l10n,
  required String localeName,
  required bool use24Hour,
  DateTime? now,
  bool sent = false,
}) {
  final when =
      formatAlertDetailTime(at,
          l10n: l10n, localeName: localeName, use24Hour: use24Hour, now: now);
  return sent ? l10n.alertDetailSent(when) : l10n.alertDetailRecorded(when);
}

/// When it happened. The battery setting can be opened while the phone is offline, so that alert carries its own time;
/// every other one has the time it reached the server.
DateTime? alertHappenedAt(Alert alert) =>
    alert.category == 'tamper' && alert.metadata['type'] == 'battery_setting_opened'
        ? DateTime.tryParse(alert.metadata['openedAt']?.toString() ?? '') ?? alert.createdAt
        : alert.createdAt;

/// Classifies preview availability from the child's authorized [socialEventsProvider] state.
///
/// Message content is never rendered here — this only decides whether to offer the
/// "Open Social activity" CTA or an explicit unavailable-preview explanation.
SocialPreviewAvailability resolveSocialPreviewAvailability(
  Alert alert,
  AsyncValue<List<SocialConcernEvent>> eventsAsync, {
  String? exactConcernId,
}) {
  return eventsAsync.when(
    loading: () => SocialPreviewAvailability.available,
    error: (err, _) {
      if (err is DioException) {
        final perm = ReadPermissionRequired.from(err);
        if (perm != null && perm.permission == 'social') {
          return SocialPreviewAvailability.noPermission;
        }
      }
      return SocialPreviewAvailability.transientError;
    },
    data: (events) {
      if (exactConcernId != null) {
        return events.any((event) =>
                event.id == exactConcernId && event.preview.isNotEmpty)
            ? SocialPreviewAvailability.available
            : SocialPreviewAvailability.expired;
      }
      if (events.isEmpty) return SocialPreviewAvailability.expired;
      final appKey =
          alert.metadata['app']?.toString().trim().toLowerCase() ?? '';
      if (appKey.isEmpty) return SocialPreviewAvailability.available;
      final hasAppMatch =
          events.any((e) => e.app.trim().toLowerCase() == appKey);
      return hasAppMatch
          ? SocialPreviewAvailability.available
          : SocialPreviewAvailability.expired;
    },
  );
}

DateTime? _socialAlertRevisionTimestamp(Alert alert) {
  final candidates = <DateTime>[
    if (alert.socialLatestAt != null) alert.socialLatestAt!,
    if (alert.lastActivityAt != null) alert.lastActivityAt!,
    if (alert.updatedAt != null) alert.updatedAt!,
    if (alert.createdAt != null) alert.createdAt!,
  ];
  final rawContextUpdated = alert.metadata['contextUpdatedAt'];
  if (rawContextUpdated is String && rawContextUpdated.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(rawContextUpdated.trim());
    if (parsed != null) candidates.add(parsed);
  }
  if (candidates.isEmpty) return null;
  candidates.sort();
  return candidates.last;
}

/// #1708: chooses whether a freshly looked-up [candidate] alert should replace [baseline]
/// on an already-open social detail screen. Rejects alert/child/category mismatches,
/// older revisions (fewer linked events, lower message count, or earlier revision timestamp),
/// and identical non-advancing snapshots (preserving the open snapshot when nothing changed).
@visibleForTesting
Alert selectFreshSocialAlert({
  required Alert baseline,
  required Alert? candidate,
  required String alertId,
}) {
  if (candidate == null) return baseline;
  if (candidate.id != alertId ||
      candidate.id != baseline.id ||
      candidate.childId != baseline.childId ||
      candidate.category != baseline.category ||
      !isSocialAlertCategory(candidate.category)) {
    return baseline;
  }
  final baseIds = baseline.socialSourceEventIds.toSet();
  final candIds = candidate.socialSourceEventIds.toSet();
  if (candIds.length < baseIds.length) return baseline;
  if (candidate.socialMessageCount < baseline.socialMessageCount) {
    return baseline;
  }
  final baseTs = _socialAlertRevisionTimestamp(baseline);
  final candTs = _socialAlertRevisionTimestamp(candidate);
  if (candIds.length == baseIds.length &&
      candidate.socialMessageCount == baseline.socialMessageCount &&
      baseTs != null &&
      candTs != null &&
      candTs.isBefore(baseTs)) {
    return baseline;
  }
  final membershipChanged = candIds.length > baseIds.length ||
      candIds.any((id) => !baseIds.contains(id));
  final countAdvanced =
      candidate.socialMessageCount > baseline.socialMessageCount;
  final newestChanged =
      candidate.newestSocialEventId != baseline.newestSocialEventId;
  final timestampAdvanced =
      candTs != null && (baseTs == null || candTs.isAfter(baseTs));
  final ackChanged = candidate.acknowledged != baseline.acknowledged;
  final directionChanged =
      normalizeFlaggedDirection(candidate.metadata['flaggedDirection']) !=
          normalizeFlaggedDirection(baseline.metadata['flaggedDirection']);
  if (!membershipChanged &&
      !countAdvanced &&
      !newestChanged &&
      !timestampAdvanced &&
      !ackChanged &&
      !directionChanged) {
    return baseline;
  }
  return candidate;
}

/// #972: Full-screen alert detail route (`/alerts/:id`) with normal Back navigation and a
/// single scrollable body (primary action inside the scroll so 200% text size never overlaps).
class AlertDetailScreen extends ConsumerStatefulWidget {
  final String alertId;
  final Alert? initialAlert;
  final DateTime Function()? nowProvider;

  const AlertDetailScreen({
    super.key,
    required this.alertId,
    this.initialAlert,
    this.nowProvider,
  });

  @override
  ConsumerState<AlertDetailScreen> createState() => _AlertDetailScreenState();
}

class _AlertDetailScreenState extends ConsumerState<AlertDetailScreen> {
  /// #1708: retains the freshest matching social alert revision adopted while this
  /// detail screen stays mounted so a subsequent loading/error/stale reload never
  /// regresses back to an older `initialAlert` snapshot.
  Alert? _retainedSocialAlert;
  Alert? _retainedBlockedAlert;
  AlertsNetworkEpoch? _openedReadEpoch;
  int _openedAtReadSeq = 0;

  void _captureReadBaseline() {
    final epoch = ref.read(alertsNetworkEpochProvider);
    _openedReadEpoch = epoch;
    _openedAtReadSeq = epoch.current;
  }

  bool _isPostOpenFreshLookup(AlertLookupResult result) =>
      result.readProvenance?.isPostOpenNetworkRead(
        openedEpoch: _openedReadEpoch,
        openedAtSeq: _openedAtReadSeq,
        currentSessionGeneration:
            ref.read(sessionScopeControllerProvider).generation,
      ) ??
      false;

  @override
  void initState() {
    super.initState();
    _captureReadBaseline();
    final opened = widget.initialAlert;
    if (opened != null) noteAlertsSeen([opened]);
  }

  @override
  void didUpdateWidget(covariant AlertDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.alertId != oldWidget.alertId ||
        widget.initialAlert?.id != oldWidget.initialAlert?.id ||
        widget.initialAlert?.childId != oldWidget.initialAlert?.childId ||
        widget.initialAlert?.category != oldWidget.initialAlert?.category) {
      _retainedSocialAlert = null;
      _retainedBlockedAlert = null;
      _captureReadBaseline();
    } else {
      final next = widget.initialAlert;
      if (next != null && isGroupedBlockedAlert(next)) {
        final changedSnapshot = !identical(next, oldWidget.initialAlert);
        final nextWithheld = next.metadata['siteNameWithheld'] == true;
        final nextDeleted = next.metadata['siteNameDeleted'] == true;
        final prevWithheld =
            oldWidget.initialAlert?.metadata['siteNameWithheld'] == true;
        final prevDeleted =
            oldWidget.initialAlert?.metadata['siteNameDeleted'] == true;
        final retainedWasWithheld =
            _retainedBlockedAlert?.metadata['siteNameWithheld'] == true;
        final retainedWasDeleted =
            _retainedBlockedAlert?.metadata['siteNameDeleted'] == true;
        final becameWithheld = nextWithheld &&
            (!prevWithheld ||
                (changedSnapshot &&
                    _retainedBlockedAlert != null &&
                    !retainedWasWithheld));
        final becameDeleted = nextDeleted &&
            (!prevDeleted ||
                (changedSnapshot &&
                    _retainedBlockedAlert != null &&
                    !retainedWasDeleted));
        if (becameWithheld) {
          _captureReadBaseline();
        }
        if ((becameWithheld || becameDeleted) && _retainedBlockedAlert != null) {
          _retainedBlockedAlert = selectFresherBlockedAlert(
            _retainedBlockedAlert!,
            next,
            allowWithheldRestore: false,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final canPop = Navigator.of(context).canPop();
    final initial = widget.initialAlert;
    final remoteAlert = ref.watch(alertByIdProvider(widget.alertId));
    // #1564 / #1708: flagged-search alerts and matching social alerts prefer a freshly
    // looked-up alert so newly grouped events reach the open detail screen; matching
    // social alerts additionally guard identity, reject older revisions, and retain the
    // newest adopted revision across subsequent loading/error reloads.
    final isLiveSocialInitial =
        initial != null && isSocialAlertCategory(initial.category);
    final AsyncValue<AlertLookupResult> alertAsync;
    if (isLiveSocialInitial) {
      final baseline = _retainedSocialAlert ?? initial;
      alertAsync = remoteAlert.when(
        data: (result) {
          if (result.status == AlertLookupStatus.found &&
              result.alert != null) {
            final selected = selectFreshSocialAlert(
              baseline: baseline,
              candidate: result.alert,
              alertId: widget.alertId,
            );
            _retainedSocialAlert = selected;
            return AsyncValue<AlertLookupResult>.data(
              AlertLookupResult.found(selected),
            );
          }
          return AsyncValue<AlertLookupResult>.data(
            AlertLookupResult.found(baseline),
          );
        },
        loading: () => AsyncValue<AlertLookupResult>.data(
          AlertLookupResult.found(baseline),
        ),
        error: (_, __) => AsyncValue<AlertLookupResult>.data(
          AlertLookupResult.found(baseline),
        ),
      );
    } else if (initial != null &&
        !isGroupedBlockedAlertCategory(initial.category) &&
        !isFlaggedSearchAlert(initial)) {
      alertAsync = AsyncValue<AlertLookupResult>.data(
        AlertLookupResult.found(initial),
      );
    } else if (remoteAlert.hasError) {
      final error = remoteAlert.error!;
      final stackTrace = remoteAlert.stackTrace ?? StackTrace.current;
      final dioError = error;
      if (dioError is DioException &&
          ReadPermissionRequired.from(dioError) != null) {
        alertAsync = AsyncValue<AlertLookupResult>.error(error, stackTrace);
      } else {
        final fallback =
            _retainedSocialAlert ?? _retainedBlockedAlert ?? initial;
        alertAsync = fallback == null
            ? AsyncValue<AlertLookupResult>.error(error, stackTrace)
            : AsyncValue<AlertLookupResult>.data(
                AlertLookupResult.found(fallback),
              );
      }
    } else if (remoteAlert.isLoading) {
      final fallback =
          _retainedSocialAlert ?? _retainedBlockedAlert ?? initial;
      alertAsync = fallback == null
          ? const AsyncValue<AlertLookupResult>.loading()
          : AsyncValue<AlertLookupResult>.data(
              AlertLookupResult.found(fallback),
            );
    } else if (remoteAlert.hasValue) {
      final result = remoteAlert.requireValue;
      if (initial == null &&
          result.status == AlertLookupStatus.found &&
          result.alert != null &&
          isSocialAlertCategory(result.alert!.category)) {
        final baseline = _retainedSocialAlert ?? result.alert!;
        final selected = selectFreshSocialAlert(
          baseline: baseline,
          candidate: result.alert,
          alertId: widget.alertId,
        );
        _retainedSocialAlert = selected;
        alertAsync = AsyncValue<AlertLookupResult>.data(
          AlertLookupResult.found(selected),
        );
      } else if (initial == null && _retainedSocialAlert != null) {
        alertAsync = AsyncValue<AlertLookupResult>.data(
          AlertLookupResult.found(_retainedSocialAlert!),
        );
      } else {
        final blockedBaseline = _retainedBlockedAlert ??
            (initial != null && isGroupedBlockedAlert(initial)
                ? initial
                : null);
        if (result.status == AlertLookupStatus.found &&
            result.alert != null &&
            isGroupedBlockedAlert(result.alert!)) {
          final selected = blockedBaseline != null
              ? selectFresherBlockedAlert(
                  blockedBaseline,
                  result.alert,
                  allowWithheldRestore: _isPostOpenFreshLookup(result),
                )
              : result.alert!;
          _retainedBlockedAlert = selected;
          alertAsync = AsyncValue<AlertLookupResult>.data(
            AlertLookupResult.found(selected),
          );
        } else if (blockedBaseline != null) {
          alertAsync = AsyncValue<AlertLookupResult>.data(
            AlertLookupResult.found(blockedBaseline),
          );
        } else {
          alertAsync = AsyncValue<AlertLookupResult>.data(
            initial != null && result.status != AlertLookupStatus.found
                ? AlertLookupResult.found(initial)
                : result,
          );
        }
      }
    } else {
      final fallback =
          _retainedSocialAlert ?? _retainedBlockedAlert ?? initial;
      alertAsync = fallback == null
          ? const AsyncValue<AlertLookupResult>.loading()
          : AsyncValue<AlertLookupResult>.data(
              AlertLookupResult.found(fallback),
            );
    }

    void openAllAlerts() {
      if (canPop) {
        Navigator.of(context).pop();
      } else {
        context.go('/alerts');
      }
    }

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const BackButtonIcon(),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: openAllAlerts,
        ),
        title: Text(l10n.alertsTitle),
      ),
      body: alertAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ErrorRetryView(
              message:
                  friendlyErrorText(l10n, err, () => l10n.alertsLoadFailed),
              onRetry: () {
                ref.invalidate(alertsProvider);
                ref.invalidate(alertByIdProvider(widget.alertId));
              },
            ),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton(
              onPressed: () => context.go('/alerts'),
              child: Text(l10n.socialAlertViewAll),
            ),
          ],
        ),
        data: (result) {
          if (result.status == AlertLookupStatus.incompleteScan) {
            return Column(
              key: const ValueKey('alertDetailLookupIncomplete'),
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ErrorRetryView(
                  message: l10n.alertsLoadFailed,
                  onRetry: () {
                    ref.invalidate(alertsProvider);
                    ref.invalidate(alertByIdProvider(widget.alertId));
                  },
                ),
                const SizedBox(height: AppSpace.sm),
                OutlinedButton(
                  onPressed: () => context.go('/alerts'),
                  child: Text(l10n.socialAlertViewAll),
                ),
              ],
            );
          }
          final alert = result.alert;
          if (alert == null) {
            return _AlertUnavailableView(
                onOpenAllAlerts: () => context.go('/alerts'));
          }
          if (!isSocialAlertCategory(alert.category)) {
            return _GeneralAlertDetailBody(
              alert: alert,
              showAllAlertsButton: !canPop,
              nowProvider: widget.nowProvider,
            );
          }
          if (ref.watch(p15AlertDetailEnabledProvider)) {
            return AlertDetailP15Body(
              alert: alert,
              showAllAlertsButton: !canPop,
              nowProvider: widget.nowProvider,
            );
          }
          return _SocialAlertDetailBody(
            alert: alert,
            showAllAlertsButton: !canPop,
            nowProvider: widget.nowProvider,
          );
        },
      ),
    );
  }
}

class _AlertUnavailableView extends StatelessWidget {
  final VoidCallback onOpenAllAlerts;
  const _AlertUnavailableView({required this.onOpenAllAlerts});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return ListView(
      key: const ValueKey('alertDetailUnavailable'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.notifications_off_outlined,
                        color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        l10n.socialAlertUnavailableTitle,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.sm),
                Text(l10n.socialAlertUnavailableBody,
                    style: theme.textTheme.bodyMedium),
                const SizedBox(height: AppSpace.md),
                FilledButton(
                  onPressed: onOpenAllAlerts,
                  child: Text(l10n.socialAlertViewAll),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SocialAlertDetailBody extends ConsumerStatefulWidget {
  final Alert alert;
  final bool showAllAlertsButton;
  final DateTime Function()? nowProvider;

  const _SocialAlertDetailBody({
    required this.alert,
    required this.showAllAlertsButton,
    this.nowProvider,
  });

  @override
  ConsumerState<_SocialAlertDetailBody> createState() =>
      _SocialAlertDetailBodyState();
}

class _SocialAlertDetailBodyState
    extends ConsumerState<_SocialAlertDetailBody> {
  @override
  void initState() {
    super.initState();
    // #1029: opening the detail screen (via feed tap or push tap) clears any "+N new" badge.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(alertsSeenProvider.notifier).markAlertOpened(widget.alert);
      }
    });
  }

  List<String> _concernTypesOf(Alert a) {
    final raw = a.metadata['concernTypes'];
    if (raw is List)
      return [for (final t in raw) '$t'.trim()]
          .where((s) => s.isNotEmpty)
          .toList();
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final showAllAlertsButton = widget.showAllAlertsButton;
    final nowProvider = widget.nowProvider;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final isEnglish = context.localeName.startsWith('en');

    final overview = ref.watch(familyProvider).valueOrNull;
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final child =
        overview?.children.where((c) => c.id == alert.childId).firstOrNull;
    final rawDevice = alert.deviceId != null
        ? overview?.devices.where((d) => d.id == alert.deviceId).firstOrNull
        : null;
    final device = rawDevice == null
        ? null
        : resolveDeviceDisplayName(rawDevice, renameOverrides);

    final appKey = alert.metadata['app']?.toString().trim().toLowerCase() ?? '';
    final isSecondCopy = alert.metadata['secondCopy'] == true;
    final appLabel =
        appKey.isEmpty ? null : socialAppLabel(appKey, l10n, isSecondCopy);
    final concernTypes = _concernTypesOf(alert);
    final title = alert.hasSocialCountSummary && appLabel != null
        ? l10n.socialAlertCountTitleFor(
            alert,
            count: alert.socialMessageCount,
            appLabel: ltrIsolate(appLabel),
          )
        : l10n.alertTitleFor(
            alert.category,
            alert.title,
            isEnglish: isEnglish,
            tamperType: alert.metadata['type']?.toString(),
          );
    final latestAt = alert.effectiveTimestamp;
    final latestClock = latestAt == null
        ? ''
        : phoneClockLabel(context, latestAt);
    final contactName = alert.socialContactName;
    final contactDisplay = contactName != null
        ? firstStrongIsolate(contactName)
        : l10n.socialAlertUnknownContact;
    final countLatestLine =
        alert.hasSocialCountSummary && latestClock.isNotEmpty
            ? l10n.socialAlertLatestAtFor(alert, latestClock)
            : null;

    final sevDot = tokens.severityDot(alert.severity);
    final sevText = tokens.severityText(alert.severity);

    final contextParts = <String>[
      if (child != null && child.displayName.isNotEmpty)
        firstStrongIsolate(child.displayName),
      if (device != null && device.effectiveName.trim().isNotEmpty)
        firstStrongIsolate(device.effectiveName.trim()),
    ];

    // #1430: open on the newest grouped concern when available, falling back to primarySocialEventId.
    final concernId = alert.newestSocialEventId;
    final eventsProvider = concernId == null
        ? socialEventsProvider(alert.childId)
        : socialConcernProvider((childId: alert.childId, eventId: concernId));
    final eventsAsync = ref.watch(eventsProvider);
    final availability = resolveSocialPreviewAvailability(alert, eventsAsync,
        exactConcernId: concernId);
    final voteEventId = answerableEventId(alert, eventsAsync);
    // #1735: the header and the card follow who wrote the flagged line; not loaded or not known is neutral.
    // This screen loads one message. For an alert that groups several it cannot see whether they all
    // agree, so it uses only what the alert itself carries.
    final flaggedEvent = concernId == null || alert.socialSourceEventIds.length > 1
        ? null
        : eventsAsync.valueOrNull
            ?.where((event) => event.id == concernId)
            .firstOrNull;
    final flaggedDirection = alertFlaggedDirection(alert, flaggedEvent);
    final senderIsService = alertSenderIsService(alert, flaggedEvent);
    final senderLine = alert.isContentSocialAlert
        ? (contactName != null ? firstStrongIsolate(contactName) : null)
        : socialContactHeaderLine(l10n, flaggedDirection, contactDisplay);
    // #1297 / #1575: a card only where the category has a dedicated one, and hidden for
    // non-protected concerns from a reported service sender.
    final coachCard = coachCardForAlert(
        alert.category, concernTypes, flaggedDirection, senderIsService, alert.severity);

    return ListView(
      key: const ValueKey('alertDetailScroll'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        // 1. Top context: title, affected app, concern, child/device, and local time.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(Icons.flag_rounded, color: sevDot, size: 24),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: WholeWordText(
                title,
                textKey: const ValueKey('alertDetailTitle'),
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        if (appLabel != null || concernTypes.isNotEmpty) ...[
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              if (appLabel != null)
                WholeNameChip(
                  ltrIsolate(appLabel),
                  key: const ValueKey('alertDetailAppChip'),
                  icon: socialAppIcon(appKey),
                ),
              for (final tag in concernTypes)
                WholeNameChip(
                  l10n.searchRiskCategory(tag),
                  key: ValueKey('alertDetailConcern-$tag'),
                  color: sevDot.withValues(alpha: 0.14),
                  side: BorderSide(color: sevDot.withValues(alpha: 0.4)),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: sevText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
        ],
        if (contextParts.isNotEmpty) ...[
          Text(
            contextParts.join(' · '),
            key: const ValueKey('alertDetailChildDevice'),
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        if (senderLine != null ||
            (!alert.isContentSocialAlert && alert.contactUncertain))
          Row(
            children: [
              if (senderLine != null)
                Flexible(
                  child: Text(
                    senderLine,
                    key: const ValueKey('alertDetailCountSub'),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                ),
              if (!alert.isContentSocialAlert && alert.contactUncertain)
                const ChatIdentityUncertaintyMarker(),
            ],
          ),
        if (countLatestLine != null) ...[
          const SizedBox(height: 2),
          Text(
            countLatestLine,
            key: const ValueKey('alertDetailCountLatest'),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ] else if (alert.createdAt != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            formatAlertLocalTime(
              alert.createdAt!,
              l10n: l10n,
              localeName: context.localeName,
              use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
              now: nowProvider?.call(),
            ),
            key: const ValueKey('alertDetailTime'),
            style: theme.textTheme.bodySmall
                ?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        if (isUrgentAlert(alert.severity, alert.category,
            [...concernTypes, ...latestMessageConcerns(alert, eventsAsync.valueOrNull)])) ...[
          const UrgentHelpNote(),
          const SizedBox(height: AppSpace.md),
        ],
        // 2. Short localized framing (never message content).
        if (appLabel != null) ...[
          Text(
            l10n.socialAlertFlaggedInApp(ltrIsolate(appLabel)),
            key: const ValueKey('alertDetailFraming'),
            style: theme.textTheme.bodyLarge,
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        // This screen links to the excerpt instead of showing it.
        AlertLimitsNote(
          hasExcerpt: availability == SocialPreviewAvailability.available && concernId != null,
        ),
        const SizedBox(height: AppSpace.lg),
        // 3. Primary Social activity action OR preview-availability / retry callout (inside scroll for 200%).
        if (availability == SocialPreviewAvailability.available) ...[
          if (concernId == null) ...[
            const PreviewUnavailableCard(
                availability: SocialPreviewAvailability.expired),
            const SizedBox(height: AppSpace.sm),
          ],
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('alertDetailOpenSocial'),
              onPressed: () => context.push(Uri(
                path: '/child/${alert.childId}/social',
                queryParameters:
                    concernId == null ? null : {'concernId': concernId},
              ).toString()),
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              label: Text(l10n.socialAlertOpenActivity),
            ),
          ),
        ] else if (availability == SocialPreviewAvailability.transientError)
          PreviewRetryCard(
            message: friendlyErrorText(
              l10n,
              eventsAsync.error ?? Exception('preview_unavailable'),
              () => l10n.alertsLoadFailed,
            ),
            onRetry: () => ref.invalidate(eventsProvider),
          )
        else
          PreviewUnavailableCard(availability: availability),
        if (!eventsAsync.isLoading || eventsAsync.hasValue) ...[
          const SizedBox(height: AppSpace.lg),
          AlertReviewFooter(
            alert: alert,
            builder: (_, reviewing) => voteEventId != null
                ? SocialVoteControls(
                    eventId: voteEventId,
                    reviewAlert: alert,
                    reviewing: reviewing,
                  )
                : AlertAcknowledgeButton(
                    buttonKey: const ValueKey('alertDetailMarkReviewed'),
                    alert: alert,
                    fullWidth: true,
                    reviewing: reviewing,
                  ),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        const Divider(),
        // 4. Conversation guide.
        if (coachCard != null) CoachCardSection(card: coachCard),
        // 5. Keep /alerts reachable when launched cold from a notification tap.
        if (showAllAlertsButton) ...[
          const SizedBox(height: AppSpace.lg),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              key: const ValueKey('alertDetailAllAlerts'),
              onPressed: () => context.go('/alerts'),
              child: Text(l10n.socialAlertViewAll),
            ),
          ),
        ],
      ],
    );
  }
}

class PreviewUnavailableCard extends StatelessWidget {
  final SocialPreviewAvailability availability;
  const PreviewUnavailableCard({super.key, required this.availability});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final noPerm = availability == SocialPreviewAvailability.noPermission;
    return Container(
      key: ValueKey(
          noPerm ? 'alertDetailPreviewNoPerm' : 'alertDetailPreviewExpired'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: tokens.surfaceVariant,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                noPerm ? Icons.lock_outline : Icons.info_outline,
                size: 20,
                color: tokens.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  noPerm
                      ? l10n.socialAlertPreviewNoPermissionTitle
                      : l10n.socialAlertPreviewExpiredTitle,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            noPerm
                ? l10n.socialAlertPreviewNoPermissionBody
                : l10n.socialAlertPreviewExpiredBody,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class PreviewRetryCard extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const PreviewRetryCard({
    super.key,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    return Container(
      key: const ValueKey('alertDetailPreviewRetry'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: tokens.surfaceVariant,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.cloud_off_outlined,
                  size: 20, color: tokens.onSurfaceVariant),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: tokens.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          FilledButton.tonalIcon(
            key: const ValueKey('alertDetailPreviewRetryButton'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.retry),
          ),
        ],
      ),
    );
  }
}

class AppAlertLeading extends StatelessWidget {
  final Alert alert;
  final AppAlertIdentity identity;

  const AppAlertLeading(
      {super.key, required this.alert, required this.identity});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (alert.requestedScreenTimeMinutes != null) {
      return Icon(Icons.more_time, size: 36, color: tokens.severityInfoText);
    }
    final request = isAccessRequestAlert(alert);
    final statusColor =
        request ? tokens.severityInfoText : tokens.onSurfaceVariant;
    final packageId = appAlertPackageId(alert);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: request
                ? tokens.severityInfoText.withValues(alpha: 0.12)
                : tokens.surfaceVariant,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(request ? Icons.pan_tool : Icons.block,
              size: 21, color: statusColor),
        ),
        const SizedBox(width: AppSpace.xs),
        AppIconBadge(
          app: InstalledApp(
            packageId: packageId,
            label: identity.name,
            iconUrl: identity.installed?.iconUrl,
          ),
          size: 36,
        ),
      ],
    );
  }
}

/// General full-screen presentation for non-social alerts opened via `/alerts/:id`
/// (e.g., `app_blocked`, `tamper`, `web_blocked`). Never queries Social previews or shows
/// the Social activity CTA.
class _GeneralAlertDetailBody extends ConsumerWidget {
  final Alert alert;
  final bool showAllAlertsButton;
  final DateTime Function()? nowProvider;

  const _GeneralAlertDetailBody({
    required this.alert,
    required this.showAllAlertsButton,
    this.nowProvider,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final isEnglish = context.localeName.startsWith('en');

    final overview = ref.watch(familyProvider).valueOrNull;
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final child =
        overview?.children.where((c) => c.id == alert.childId).firstOrNull;
    final rawDevice = alert.deviceId != null
        ? overview?.devices.where((d) => d.id == alert.deviceId).firstOrNull
        : null;
    final device = rawDevice == null
        ? null
        : resolveDeviceDisplayName(rawDevice, renameOverrides);
    final isAppBlocked = alert.category == 'app_blocked';
    final isChildDeleted = alert.category == 'child_deleted';
    final isTimeRequest = alert.requestedScreenTimeMinutes != null;
    final installed = isAppBlocked && !isTimeRequest
        ? alertInstalledAppsReport(
            ref.watch(installedAppsByDeviceProvider(alert.childId)).valueOrNull,
            alert.deviceId,
          )
        : null;
    final identity = resolveAppAlertIdentity(alert, installed,
        fallbackName: l10n.unknownApp);
    final childName = child?.displayName ?? l10n.childFallback;

    final title = isAppBlocked
        ? appAlertTitle(
            alert: alert,
            l10n: l10n,
            childName: childName,
            identity: identity,
          )
        : isChildDeleted
            ? formatChildDeletedAlertTitle(alert, l10n, isEnglish: isEnglish)
            : l10n.alertTitleFor(
                alert.category,
                alert.title,
                isEnglish: isEnglish,
                tamperType: alert.metadata['type']?.toString(),
                childName: child?.displayName ??
                    (alert.metadata['bodyParams'] as Map?)?['childName']
                        ?.toString(),
              );
    final sevDot = tokens.severityDot(alert.severity);
    final contextParts = isChildDeleted
        ? const <String>[]
        : <String>[
            if (child != null && child.displayName.isNotEmpty)
              firstStrongIsolate(child.displayName),
            if (device != null && device.effectiveName.trim().isNotEmpty)
              firstStrongIsolate(device.effectiveName.trim()),
          ];
    // #1297: a card only where the category has a dedicated one; routine alerts get none.
    final coachCard = coachCardForAlert(alert.category);
    final body = isAppBlocked
        ? appAlertBody(
            alert: alert,
            l10n: l10n,
            childName: childName,
          )
        : formatGeneralAlertBody(
            alert,
            l10n: l10n,
            localeName: context.localeName,
            use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
            now: nowProvider?.call(),
            // #1066: the real name only — an unknown child must take the Bureau's NoName line
            // rather than read "on Your child's phone" inside the named sentence.
            childName: child?.displayName,
            viewerIsOwner: overview?.parent.role == 'owner',
          );
    final onlyInEnglish = isAlertTextOnlyInEnglish(alert, body, context.localeName);
    final blockedAttemptLine = blockedAttemptCountLine(context, alert);
    final latestEventId = socialVoteEventId(alert);
    final voteEvents = latestEventId == null
        ? const AsyncData<List<SocialConcernEvent>>([])
        : ref.watch(socialConcernProvider(
            (childId: alert.childId, eventId: latestEventId)));
    final voteEventId = answerableEventId(alert, voteEvents);
    final footerReady = !voteEvents.isLoading || voteEvents.hasValue;

    return ListView(
      key: const ValueKey('alertDetailGeneralScroll'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isAppBlocked)
              AppAlertLeading(alert: alert, identity: identity)
            else if (isChildDeleted)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(
                  Icons.person_remove,
                  key: const ValueKey('alertDetailChildDeletedIcon'),
                  color: sevDot,
                  size: 24,
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(Icons.notifications_active_outlined,
                    color: sevDot, size: 24),
              ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: WholeWordText(
                title,
                textKey: const ValueKey('alertDetailTitle'),
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        if (contextParts.isNotEmpty) ...[
          Text(
            contextParts.join(' · '),
            key: const ValueKey('alertDetailChildDevice'),
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        if (alert.createdAt != null) ...[
          Text(
            sosPressedText(alert,
                    l10n: l10n,
                    use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
                    now: nowProvider?.call()) ??
                (isTimeRequest
                ? l10n.alertDetailSent(l10n.alertAtTime(
                    formatTimeRequestTimestamp(
                      context,
                      alert.createdAt!,
                      now: nowProvider?.call(),
                      forceDate: alert.timeRequestExpired,
                    ),
                  ))
                : formatAlertLocalTime(
                    alertHappenedAt(alert)!,
                    l10n: l10n,
                    localeName: context.localeName,
                    use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
                    now: nowProvider?.call(),
                    sent: isAccessRequestAlert(alert),
                  )),
            key: const ValueKey('alertDetailTime'),
            style: theme.textTheme.bodySmall
                ?.copyWith(color: tokens.onSurfaceVariant),
          ),
          SizedBox(
            height: blockedAttemptLine != null ? AppSpace.xs : AppSpace.md,
          ),
        ],
        if (blockedAttemptLine != null) ...[
          Text(
            blockedAttemptLine,
            key: const ValueKey('alertDetailAttemptCount'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpace.md),
        ],
        if (body.trim().isNotEmpty) ...[
          if (onlyInEnglish) ...[
            EnglishText(body, key: const ValueKey('alertDetailBody'), style: theme.textTheme.bodyLarge),
            const SizedBox(height: AppSpace.sm),
            Text(
              l10n.alertOnlyInEnglish,
              key: const ValueKey('alertDetailOnlyInEnglish'),
              style: theme.textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
            ),
          ] else
            Text(
              withCrossingTime(context, alert, body, now: nowProvider?.call()),
              key: const ValueKey('alertDetailBody'),
              style: theme.textTheme.bodyLarge,
            ),
          const SizedBox(height: AppSpace.md),
        ],
        if (alert.category == afterRestoreCategory) ...[
          FilledButton(
            key: const ValueKey('alertDetailCheckSettings'),
            // Rules, dates of birth and pairing are on the child's page. With several children Home lists them.
            onPressed: () {
              final children = overview?.children ?? const <Child>[];
              children.length == 1 ? context.push('/child/${children.single.id}') : context.go('/');
            },
            child: Text(l10n.alertAfterRestoreButton),
          ),
          const SizedBox(height: AppSpace.md),
        ],
        // #2248: the time that was chosen with the PIN. An older server sends no `openUntil`.
        if (alert.metadata['type'] == 'unlocked_by_parent_pin' && alert.metadata.containsKey('openUntil')) ...[
          Text(
            pinOpenUntilText(
              context,
              DateTime.tryParse(alert.metadata['openUntil']?.toString() ?? ''),
              now: nowProvider?.call(),
            ),
            key: const ValueKey('alertDetailPinOpenUntil'),
            style: theme.textTheme.bodyLarge,
          ),
          const SizedBox(height: AppSpace.md),
        ],
        // #1133: the question as it is now; the computer may have been changed again since this alert.
        if (alert.metadata['type'] == 'computer_zone_changed' && device != null)
          ComputerZoneQuestion(
            device: device,
            shownAbove: alert,
            padding: const EdgeInsets.only(bottom: AppSpace.lg),
          ),
        if (suggestiveSiteDomain(alert) != null) ...[
          SuggestiveSiteAction(key: ValueKey(alert.id), alert: alert),
          const SizedBox(height: AppSpace.lg),
        ],
        if (isFlaggedSearchAlert(alert)) ...[
          SearchAlertWordsSection(
            alert: alert,
            nowProvider: nowProvider,
          ),
          const SizedBox(height: AppSpace.lg),
        ],
        if (isAccessRequestAlert(alert)) ...[
          AccessRequestActions(
            alert: alert,
            identity: identity,
            nowProvider: nowProvider,
          ),
          const SizedBox(height: AppSpace.lg),
        ],
        if ((timeRequestActionsEnabled || alert.timeRequestExpired) &&
            isTimeRequest) ...[
          TimeRequestActions(key: ValueKey(alert.id), alert: alert),
          const SizedBox(height: AppSpace.lg),
        ],
        if (alert.category == 'sos' && alert.location != null) ...[
          Builder(builder: (_) {
            final fix = alert.location!;
            final text = SosFixText.of(
                alert, fix, nowProvider?.call() ?? DateTime.now());
            final accuracy = text.accuracyClause(l10n, fix);
            return Column(
              key: const ValueKey('alert-sos-location'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text.locationLine(l10n, fix.isolatedCoords),
                  key: const ValueKey('alert-sos-location-line'),
                  style: theme.textTheme.bodyLarge,
                ),
                if (accuracy != null)
                  Text(
                    accuracy,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.hintColor),
                  ),
                const SizedBox(height: AppSpace.md),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  children: sosAlertActions(
                    l10n: l10n,
                    mapAvailable: ref.watch(mapAvailableProvider)(theme.platform),
                    onShowOnMap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => FamilyMapScreen(
                            focus: MapFocus.fromFix(
                              fix,
                              label: text.pinCaption(l10n, title),
                              accuracyM: fix.accuracyM,
                            ),
                          ),
                        ),
                      );
                    },
                    onOpenInMaps: () async {
                      final uri = Uri.parse(
                        'https://www.google.com/maps/search/?api=1&query=${fix.lat},${fix.lng}',
                      );
                      await launchUrl(uri,
                          mode: LaunchMode.externalApplication);
                    },
                    onCopy: () async {
                      await Clipboard.setData(
                          ClipboardData(text: fix.copyText));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(l10n.alertCoordinatesCopied)));
                      }
                    },
                  ),
                ),
              ],
            );
          }),
          const SizedBox(height: AppSpace.lg),
        ],
        if (alert.category == 'tamper' &&
            alert.metadata['type']?.toString() == 'block_bypass' &&
            alert.metadata['layout']?.toString() == 'call') ...[
          Text(
            l10n.alertCallBypassNote,
            key: const ValueKey('alert-call-bypass-note'),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.error),
          ),
          const SizedBox(height: AppSpace.lg),
        ],
        if (isNewAppAlert(alert)) ...[
          NewAppActions(key: ValueKey('newApp-${alert.id}'), alert: alert),
          const SizedBox(height: AppSpace.md),
        ],
        if (footerReady &&
            !isAccessRequestAlert(alert) &&
            !((timeRequestActionsEnabled || alert.timeRequestExpired) &&
                isTimeRequest)) ...[
          AlertReviewFooter(
            alert: alert,
            builder: (_, reviewing) => voteEventId != null
                ? SocialVoteControls(
                    eventId: voteEventId,
                    reviewAlert: alert,
                    reviewing: reviewing,
                  )
                : AlertAcknowledgeButton(
                    buttonKey: const ValueKey('alertDetailMarkReviewed'),
                    alert: alert,
                    fullWidth: true,
                    reviewing: reviewing,
                  ),
          ),
          const SizedBox(height: AppSpace.lg),
        ],
        if (!isChildDeleted && coachCard != null) ...[
          const Divider(),
          CoachCardSection(card: coachCard),
        ],
        if (showAllAlertsButton) ...[
          const SizedBox(height: AppSpace.lg),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              key: const ValueKey('alertDetailAllAlerts'),
              onPressed: () => context.go('/alerts'),
              child: Text(l10n.socialAlertViewAll),
            ),
          ),
        ],
      ],
    );
  }
}

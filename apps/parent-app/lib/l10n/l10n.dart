import 'package:flutter/widgets.dart';

import '../api/models.dart';
import '../core/ltr_isolate.dart';
import '../providers/locale_provider.dart' show isRtlLanguageCode;

import 'app_localizations.dart';

export 'app_localizations.dart';

/// `context.l10n` is the screen-facing entry point for translated copy.
extension AppLocalizationsContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);

  /// BCP-47 tag used by `intl`'s `DateFormat`, so month and weekday names
  /// follow the app locale instead of the host process default.
  String get localeName => Localizations.localeOf(this).toLanguageTag();
}

/// The alert categories the API accepts, in the order `InternalAlertSchema`
/// lists them (`services/api/src/routes/alerts.ts`). This is the one place the
/// app enumerates them: `alertTitleFor` maps every entry, and
/// `localization_test.dart` iterates this list so a category that falls through
/// to the generic title fails the suite instead of showing "Alert"/"تنبيه".
const serverAlertCategories = <String>[
  'web_threat',
  'app_blocked',
  'screen_time_exceeded',
  'geofence',
  'sos',
  'ai_concern',
  'cyberbullying',
  'self_harm',
  'grooming',
  'tamper',
  'vpn_detected',
  'install_request',
  'app_first_used',
  'update_declined',
  'unknown_contact',
  'ring',
  'helpline_visit',
];

/// A build number from alert metadata (the phone sends text, the server a number), in Western digits
/// and isolated for right-to-left text. Null when it is not a positive whole number.
String? updateBuildLabel(Object? raw) {
  final text = switch (raw) {
    int() => '$raw',
    String() => raw.trim(),
    _ => '',
  };
  return RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(text) ? ltrIsolate(text) : null;
}

/// Human labels for values that cross the API boundary. Unknown values fall
/// back to the raw API value rather than disappearing.
extension AppLocalizationsLabels on AppLocalizations {
  /// #1799: with a known [targetBuild] the parent reads which build is waiting and which button to
  /// tap. Rows without a build number keep the older wording.
  String blockedUpdateBody(Object? reason, {Object? targetBuild}) {
    final build = updateBuildLabel(targetBuild);
    return switch (reason) {
      'notifications_blocked' => build == null
          ? alertBodyUpdateNotificationsBlocked
          : alertBodyUpdateNotificationsBlockedVersioned(build),
      'verification_refused' => alertBodyUpdateVerificationRefused,
      _ => build == null
          ? alertBodyUpdateBlocked
          : alertBodyUpdateBlockedVersioned(build),
    };
  }

  /// #1799: the information row after an update, naming the installed build when the phone sent it.
  String agentUpdatedBody(Object? build) {
    final label = updateBuildLabel(build);
    return label == null
        ? alertBodyAgentUpdated
        : alertBodyAgentUpdatedVersioned(label);
  }

  /// #1798: chooses content wording for video/watch/browse alerts (e.g. YouTube)
  /// and keeps chat-message wording for messaging apps.
  String socialAlertCountTitleFor(
    Alert alert, {
    required int count,
    required String appLabel,
  }) =>
      alert.isContentSocialAlert
          ? socialAlertContentCountTitle(count, appLabel)
          : socialAlertCountTitle(count, appLabel);

  /// #1798: follow-up summary wording split between content and chat messages.
  String socialAlertMorePushFor(
    Alert alert, {
    required int count,
    required String child,
    required String appLabel,
  }) =>
      alert.isContentSocialAlert
          ? socialAlertMoreContentPush(count, child, appLabel)
          : socialAlertMorePush(count, child, appLabel);

  /// #1798: timestamp label split so Arabic content alerts do not say "آخر رسالة".
  String socialAlertLatestAtFor(Alert alert, String time) =>
      alert.isContentSocialAlert
          ? socialAlertLatestContentAt(time)
          : socialAlertLatestAt(time);

  String weekdayShort(int day) => switch (day) {
        1 => weekdayMon,
        2 => weekdayTue,
        3 => weekdayWed,
        4 => weekdayThu,
        5 => weekdayFri,
        6 => weekdaySat,
        7 => weekdaySun,
        _ => '?',
      };

  /// #801: the days a shared school window covers, in the app's own words.
  ///
  /// Arabic joins with a space then «و» attached to the next name and nothing after it — no commas, no
  /// ranges (Arabic Language Bureau, #604 `6855810357`). English uses the same short labels separated by
  /// commas, which that ruling also allows. Seven days, or none, read as one phrase.
  String schoolDaysList(Iterable<int> days) {
    final ordered = [
      for (final day in days.toSet().toList()..sort())
        if (day >= 1 && day <= 7) day,
    ];
    if (ordered.isEmpty || ordered.length == 7) return weekdayAllDays;
    final names = [for (final day in ordered) weekdayShort(day)];
    if (localeName.startsWith('ar')) return names.join(' و');
    if (isRtlLanguageCode(localeName)) return names.join('، ');
    return names.join(', ');
  }

  /// Names in one line. Arabic joins with «و», as in [schoolDaysList].
  String nameList(List<String> names) {
    if (localeName.startsWith('ar')) return names.join(' و');
    return names.join(isRtlLanguageCode(localeName) ? '، ' : ', ');
  }

  String webCategory(String category) => switch (category) {
        'pornography' => categoryPornography,
        'gambling' => categoryGambling,
        'drugs' => categoryDrugs,
        'violence' => categoryViolence,
        'weapons' => categoryWeapons,
        'hate' => categoryHate,
        'self_harm' => categorySelfHarm,
        'dating' => categoryDating,
        'social_media_nsfw' => categorySocialMediaNsfw,
        'chat_random' => categoryChatRandom,
        'proxies_vpn' => categoryProxiesVpn,
        'warez' => categoryWarez,
        'ai_chatbots' => categoryAiChatbots,
        'lgbt' => categoryLgbt,
        'social_media' => categorySocialMedia,
        'chat' => categoryChat,
        _ => category,
      };

  /// The short label under an alert's title, by **type** — the same 14
  /// categories as [serverAlertCategories], never a vocabulary of its own. A
  /// value the app does not know yet falls back to the raw key, so a new server
  /// category shows up as itself instead of a blank line, and the drift test
  /// fails before one ships.
  String alertCategory(String category) => switch (category) {
        'web_threat' => alertCategoryWebThreat,
        'suggestive_site' => alertTitleSuggestiveSite,
        'app_blocked' => alertCategoryAppBlocked,
        'screen_time_exceeded' => alertCategoryScreenTime,
        'geofence' => alertCategoryGeofence,
        'sos' => alertCategorySos,
        'ai_concern' => alertCategoryAiConcern,
        'cyberbullying' => alertCategoryCyberbullying,
        'self_harm' => alertCategorySelfHarm,
        'grooming' => alertCategoryGrooming,
        'tamper' => alertCategoryTamper,
        'vpn_detected' => alertCategoryVpnDetected,
        'install_request' => alertCategoryInstallRequest,
        // #1066 Part E: Claude's ruling (10 Dec) — no new English for the category label; it points
        // at the title the Bureau already signed, so it cannot drift from the alert it describes.
        'app_first_used' => alertTitleAppFirstUsed,
        'update_declined' => alertCategoryUpdateDeclined,
        'unknown_contact' => alertCategoryUnknownContact,
        'device_restarted' => alertCategoryDeviceRestarted,
        'ring' => alertTitleRing,
        'social_concern' => alertCategorySocialConcern,
        'gaming_chat' => alertCategoryGamingChat,
        'child_deleted' => alertCategoryChildDeleted,
        'helpline_visit' => alertCategoryHelplineVisit,
        'device_pin_reset' => commandResetPin,
        'after_restore' => alertTitleAfterRestore,
        _ => category,
      };

  /// "Update not confirmed on {computer}", or without the name when the alert carries none (#624).
  String alertTitleUpdateNotConfirmedOn(String? computer) {
    final name = computer?.trim() ?? '';
    return name.isEmpty ? alertTitleUpdateNotConfirmedGeneric : alertTitleUpdateNotConfirmed(firstStrongIsolate(name));
  }

  /**
   * The title shown for an alert, chosen by **type**, never by matching the server's English text (#159).
   *
   * The titles Karim flagged ("SOS pressed", "Blocked site visited", "Daily limit reached") arrive from the
   * server in English and were rendered verbatim on an Arabic screen. Matching the English string would break
   * the moment the server reworded one, and would leave every new type in English anyway — so the app maps
   * every category in [serverAlertCategories] to a translated title.
   *
   * A category the app does not know yet is the one case where the two locales differ: English shows the
   * server's own [serverTitle] (it is already English, and it beats a bare "Alert"), any other locale shows
   * the translated generic, so English never leaks onto an Arabic screen. Hence [isEnglish].
   */
  String alertTitleFor(
    String category,
    String serverTitle, {
    required bool isEnglish,
    String? tamperType,
    String? childName,
    String? computer,
  }) => switch (category) {
        'web_threat' => alertTitleBlockedSite,
        'suggestive_site' => alertTitleSuggestiveSite,
        'app_blocked' => alertTitleAppBlocked,
        'screen_time_exceeded' => alertTitleDailyLimit,
        'geofence' => alertTitleGeofence,
        'sos' => alertTitleSos,
        'ai_concern' => alertTitleAiConcern,
        'cyberbullying' => alertTitleCyberbullying,
        'self_harm' => alertTitleSelfHarm,
        'grooming' => alertTitleGrooming,
        // #443 / #453 / #1010: a tamper alert's `metadata.type` names what happened, where a title says more
        // than "protection tampered with". Unknown types keep the generic tamper title.
        'tamper' => switch (tamperType) {
            'block_bypass' => alertTitleBlockBypass,
            'agent_data_cleared' => alertTitleDataCleared,
            'app_uninstalled' => alertTitleAppUninstalled,
            // A computer could not put up the lock screen for a Lock or a bedtime (#628).
            'lock_screen_missing' => alertTitleLockScreenMissing,
            'protection_removed_for_uninstall' =>
              alertTitleProtectionRemovedForUninstall,
            'protection_ended' => alertTitleProtectionEnded,
            'consent_withdrawn' => alertTitleConsentWithdrawn(
                (childName ?? '').trim().isEmpty ? childFallback : firstStrongIsolate(childName!.trim())),
            'time_zone_check' => alertTitleTimeZoneCheck,
            'protection_on_again' => alertTitleProtectionOnAgain,
            'setup_complete' => alertTitleSetupComplete,
            // The server's 30-minute check sends the first; the phone, and the server after setup, the second (#2167).
            'setup_incomplete' ||
            'setup_incomplete_permissions' =>
              alertTitleSetupIncomplete,
            // The server's own type for a permission that goes missing after setup was completed.
            'permission_missing' => alertTitlePermissionMissing,
            'miui_launch_blocked' => alertTitlePhoneBlockedScreen,
            // The same device paired again, not a new one.
            'device_replaced' => alertTitleDeviceReplaced,
            'tray_pipe_create_failed' => alertTitleComputerPartNotStarted,
            'tray_offline_fallback' => alertTitleComputerLocked,
            'restriction_store_write_failed' => alertTitleRestrictionNotSaved,
            'computer_zone_changed' => alertTitleComputerZone,
            'update_not_confirmed' => alertTitleUpdateNotConfirmedOn(computer),
            'location_disabled' => alertTitleLocationDisabled,
            'location_restored' => alertTitleLocationRestored,
            'accessibility_restored' => alertTitleAccessibilityRestored,
            // #1707: the child phone is not exempt from battery limits (sent once per episode).
            'battery_exemption_lost' => alertTitleBatteryExemptionLost,
            // ADR-0098: the parent PIN opened OSRA's battery setting on the child's phone.
            'battery_setting_opened' => alertTitleBatterySettingOpened,
            'notifications_off' => alertTitleNotificationsOff,
            'precise_location_off' => alertTitlePreciseLocationOff,
            'replaced' => alertTitleAgentUpdated,
            'device_silent' => alertTitleDeviceSilent,
            // `AccessibilityOffReceiver` sends 'accessibility'; `TamperAlertWorker` sends 'accessibility_off'.
            'accessibility' || 'accessibility_off' => alertTitleProtectionOff,
            'device_admin_removed' => alertTitleAdminRemoved,
            'unpaired_by_parent_pin' => alertTitleUnpairedByParentPin,
            'parent_pin_set' => alertTitleParentPinSet,
            // #2024: a locked child phone was opened with the parent PIN.
            'unlocked_by_parent_pin' => alertTitleUnlockedByParentPin,
            'protection_screen_opened' => alertTitleRemovalAttempt,
            'parent_pin_locked' => alertTitlePinLocked,
            'parent_pin_count_reset' => alertTitlePinPaused,
            'content_filter_disconnected' || 'proxy_failed' => alertTitleFilterOff,
            'private_dns_bypass' || 'proxy_disabled' => alertTitleFilterBypassed,
            'overlay_revoked' => alertTitleOverlayRevoked,
            _ => alertTitleTamper,
          },
        'vpn_detected' => alertTitleVpnDetected,
        'install_request' => alertTitleInstallRequest,
        'app_first_used' => alertTitleAppFirstUsed,
        'update_declined' => switch (tamperType) {
            'update_overdue' => alertTitleUpdateOverdue,
            'update_blocked' => (childName != null && childName.trim().isNotEmpty)
                ? alertTitleUpdateBlocked(firstStrongIsolate(childName.trim()))
                : alertTitleUpdateBlockedGeneric,
            _ => alertTitleUpdateDeclined,
          },
        'unknown_contact' => alertTitleUnknownContact,
        'device_restarted' => alertDeviceRestartedTitle,
        'ring' => alertTitleRing,
        'social_concern' => alertTitleSocialConcern,
        'gaming_chat' => alertTitleGamingChat,
        'helpline_visit' => alertTitleHelplineVisit,
        'device_pin_reset' => tamperType == 'device_pin_reset_refused'
            ? alertTitleDevicePinResetRefused
            : alertTitleDevicePinReset,
        'after_restore' => alertTitleAfterRestore,
        _ => isEnglish ? serverTitle : alertTitleGeneric,
      };

  /// Labels for the `concernTypes` tags on search results and social rows.
  ///
  /// The vocabulary is the AI engine's `CATEGORIES` (`services/ai-engine/model.py`, minus `safe`) plus the
  /// local search patterns in `services/api/src/routes/content.ts` and the Social timing tag.
  /// A tag with no label falls back to the raw key.
  String searchRiskCategory(String tag) => switch (tag.trim().toLowerCase()) {
        'self_harm' => riskSelfHarm,
        'substance_use' => riskSubstanceUse,
        'substance_abuse' => riskSubstanceAbuse,
        'adult_content' => riskAdultContent,
        'sexual_content' || 'explicit_content' => riskSexualContent,
        'cyberbullying' => riskCyberbullying,
        'grooming' || 'grooming_risk' => riskGrooming,
        'violence' => riskViolence,
        'hate_speech' => riskHateSpeech,
        'gambling' => categoryGambling,
        'ai_concern' => riskAiConcern,
        'late_night' => riskLateNight,
        _ => tag,
      };

  String severityName(String severity) => switch (severity) {
        'critical' => severityCritical,
        'warning' => severityWarning,
        'info' => severityInfo,
        _ => severity,
      };

  String commandType(String type) => switch (type) {
        'lock' => commandLock,
        'unlock' => commandUnlock,
        'ring' => commandRing,
        'stop_ring' => commandStopRing,
        'sos_clear' => commandClearSos,
        'pause' => commandPauseDevice,
        'resume' => commandResumeDevice,
        'pause_internet' => commandPauseInternet,
        'resume_internet' => commandResumeInternet,
        'bonus_time' => commandBonusTime,
        'wind_down' => commandWindDown,
        'locate_now' => commandLocateNow,
        'rules_updated' => commandRulesUpdated,
        'consent_granted' => commandConsentGranted,
        'consent_revoked' => commandConsentRevoked,
        'reset_pin' => commandResetPin,
        _ => type.replaceAll('_', ' '),
      };

  String commandStatus(String status) => switch (status) {
        'acked' => statusConfirmed,
        'delivered' => statusDelivered,
        'failed' => statusFailed,
        'expired' => statusExpired,
        'unconfirmed' => statusUnconfirmed,
        _ => statusPending,
      };
}


String alertBodyFor(Alert alert, AppLocalizations l10n) {
  if (alert.category != 'ring') return alert.body;
  final bodyKey = alert.metadata['bodyKey'];
  if (bodyKey == 'alertBodyRingGeneric') return l10n.alertBodyRingGeneric;
  final params = alert.metadata['bodyParams'];
  final values = params is Map ? params : const <String, dynamic>{};
  final ringId = values['ringId']?.toString() ?? '';
  if (ringId.isEmpty) return alert.body;
  switch (bodyKey) {
    case 'alertBodyRingChildDismissed':
      final count = values['dismissalCount'] is num
          ? (values['dismissalCount'] as num).toInt()
          : int.tryParse('${values['dismissalCount']}') ?? 0;
      return count > 0 ? l10n.alertBodyRingChildDismissed(count) : alert.body;
    case 'alertBodyRingPinStopped':
      return l10n.alertBodyRingPinStopped;
    case 'alertBodyRingParentStopped':
      return l10n.alertBodyRingParentStopped;
    case 'alertBodyRingTimedOut':
      return values['afterRestart'] == true
          ? l10n.alertBodyRingAfterRestart
          : l10n.alertBodyRingTimedOut;
    default:
      return alert.body;
  }
}

import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/play_protect_update_card.dart';
import '../dashboard/dashboard_screen.dart' show formatLastSeen;
import 'awaiting_restart_notice.dart';

/// ADR-0034 decision 3 — "Phone setup": what this phone says it can do, and what is missing.
///
/// The states are the **phone's own verdict** (`CapabilitiesPolicy` on the device), with one exception:
/// `not_supported` is the *server's* word from its static table, so it reads as "not in this version" rather
/// than as a fault of the phone. A feature the device never mentioned is **not shown at all** — a build that
/// cannot do something omits the key instead of claiming it, and a blank is more honest than "not available".
///
/// Nothing here is derived: the parent app repeats what the agent reported, the same way the agent's lock
/// verdict is the one a `lock` command obeys.
class PhoneSetupSection extends StatelessWidget {
  final Device device;
  final String? childName;

  /// The time the rules wait is measured against; tests set it.
  final DateTime? now;
  const PhoneSetupSection(
      {super.key, required this.device, this.childName, this.now});

  /// An iPhone sends this again as soon as its rules are in force, so a report that has stood this long is not the
  /// short moment after pairing or a restart.
  static const rulesNotActiveAfter = Duration(minutes: 15);

  /// The server's `GRANT_KEYS`, verbatim (`packages/shared-types/src/capabilities.ts`).
  ///
  /// Kept here so a test can compare the two lists: a grant added to the shared vocabulary without a label
  /// below would otherwise reach a parent as `• full_screen_intent` in the "what to fix" list.
  static const grantKeys = [
    'accessibility',
    'usage_access',
    'overlay',
    'device_admin',
    'web_filter',
    'location',
    'private_dns',
    'battery',
    'usb_debugging',
    'notification_listener',
    'full_screen_intent',
    'miui_popup',
    'family_controls',
    'background_refresh',
    'install_updates',
    'notifications',
  ];

  /// The order the ADR lists features in; anything else the phone reports is appended after them.
  static const featureOrder = [
    'lock_screen',
    'app_blocking',
    'screen_time',
    'web_filter',
    'pause_internet',
    'location',
    'uninstall_guard',
    'notification_scan',
    'call_sms_log',
  ];

  /// #1454 item 5: retired feature keys hidden even when still reported by older child APKs.
  static const _retiredFeatureKeys = {'pause_screen'};

  static const _computers = {'windows', 'macos'};

  static bool _isComputer(Device device) =>
      _computers.contains(device.platform.toLowerCase());

  static String title(AppLocalizations l10n, Device device) =>
      _isComputer(device) ? l10n.computerSetupTitle : l10n.phoneSetupTitle;

  /// The child's own account on this computer can turn OSRA off, and the computer says so itself.
  static bool childIsAdministrator(Device device) =>
      _isComputer(device) &&
      device.setup?.features['child_account_admin'] == 'degraded';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isComputer = _computers.contains(device.platform.toLowerCase());
    // The last report is from before protection stopped, so "This phone is protected" would not be true.
    if (device.awaitingRestart) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
        child: AwaitingRestartNotice(device: device),
      );
    }
    // `setup` is never null from a current server: it answers with the projection and puts
    // `reportedAt: null` inside it when the phone has never reported (issue #601). Reading only the
    // object made every device look reported; reading only the timestamp is the one honest test.
    final setup = device.hasCapabilityReport ? device.setup : null;
    if (setup == null) {
      // Every agent older than this report, and every phone before its first upload. "We do not know yet",
      // never "nothing works".
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
            AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
        child: Text(isComputer ? l10n.computerSetupNeverReported : l10n.phoneSetupNeverReported,
            style: Theme.of(context).textTheme.bodySmall),
      );
    }

    final accountNotNamed = setup.childAccount == 'not_named';
    final accountNoAnswer = setup.childAccount == 'no_answer';
    // Never "all in place" while the computer can't say, also on the first day, before the sentence comes.
    final accountOpen = setup.childAccount != null ||
        (device.platform.toLowerCase() == 'windows' &&
            setup.features['child_account_admin'] == 'unavailable');
    final age = formatLastSeen(context, setup.reportedAt);
    final features = [
      ...featureOrder.where(setup.features.containsKey),
      ...setup.features.keys.where(
        (k) =>
            !featureOrder.contains(k) &&
            !_retiredFeatureKeys.contains(k) &&
            // "Standard account · Not available" would read as if the child had no standard account.
            !(accountOpen && k == 'child_account_admin'),
      ),
    ];

    // An iPhone sends this pair only while its stored rules are not in force (osra#2149).
    final rulesNotInForce = device.platform.toLowerCase() == 'ios' &&
        setup.features['app_blocking'] == 'degraded' &&
        setup.features['screen_time'] == 'degraded';
    final rulesNotActive = rulesNotInForce &&
        (now ?? DateTime.now()).difference(setup.reportedAt!) >=
            rulesNotActiveAfter;

    return Padding(
      key: const ValueKey('phoneSetupSection'),
      padding: const EdgeInsetsDirectional.fromSTEB(
          AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title(l10n, device),
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpace.xxs),
          Text(
            setup.stale
                ? (isComputer ? l10n.computerSetupStale(age) : l10n.phoneSetupStale(age))
                : l10n.phoneSetupReported(age),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpace.xs),
          // The "what to fix" list first: it is the only part a parent can act on.
          if (rulesNotActive)
            _line(context, Icons.priority_high, context.tokens.warn,
                l10n.phoneSetupRulesNotActive),
          if (accountNotNamed) _accountStep(context, l10n),
          if (accountNoAnswer)
            _line(context, Icons.priority_high, context.tokens.warn,
                l10n.phoneSetupChildAccountNoAnswer),
          if (setup.missing.isEmpty && !accountOpen)
            _line(
              context,
              Icons.check_circle_outline,
              context.tokens.ok,
              device.tracksSetupCompletion &&
                      device.setupCompletedAt != null &&
                      !rulesNotInForce
                  ? l10n.phoneSetupProtected
                  : isComputer
                      ? l10n.computerSetupNothingMissing
                      : l10n.phoneSetupNothingMissing,
            )
          else if (setup.missing.isNotEmpty) ...[
            _line(
              context,
              Icons.priority_high,
              context.tokens.warn,
              device.tracksSetupCompletion && device.setupCompletedAt == null
                  ? (childName == null
                      ? l10n.phoneSetupStepsLeftThisPhone(setup.missing.length)
                      : l10n.phoneSetupStepsLeft(
                          firstStrongIsolate(childName!), setup.missing.length))
                  : isComputer
                      ? l10n.computerSetupFixList
                      : l10n.phoneSetupFixList,
            ),
            for (final grant in setup.missing)
              Padding(
                padding: const EdgeInsetsDirectional.only(
                    start: AppSpace.lg, top: AppSpace.xxs),
                child: Text(
                    grant == 'notifications' &&
                            setup.notificationsOffSince != null
                        ? '• ${grantLabel(l10n, grant)}\n${l10n.phoneSetupOffSince(formatLastSeen(context, setup.notificationsOffSince))}'
                        : '• ${grantLabel(l10n, grant)}',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
          if (setup.updateStale)
            _line(context, Icons.update, context.tokens.warn, l10n.phoneSetupUpdateStale),
          if (setup.pendingUpdate case final pending? when showsFullChildHelp) ...[
            const SizedBox(height: AppSpace.sm),
            PlayProtectUpdateCard.updateWaiting(
              childName: childName,
              pendingUpdate: pending,
            ),
          ],
          if (childIsAdministrator(device))
            _line(
              context,
              Icons.admin_panel_settings_outlined,
              context.tokens.warn,
              l10n.p06AdminWarning(firstStrongIsolate(childName ?? '')),
            ),
          if (features.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xs),
            Wrap(
              spacing: AppSpace.xs,
              runSpacing: AppSpace.xxs,
              children: [
                for (final f in features)
                  _featureChip(context, l10n, f, setup.features[f]!)
              ],
            ),
          ],
          // osra-security#6 item 2: another space is not a fault by itself, but it is where OSRA cannot see.
          for (final kind in _profileKinds(setup.profiles))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: AppSpace.xxs),
              child: _line(context, Icons.layers_outlined, context.tokens.warn,
                  _profileText(l10n, kind)),
            ),
        ],
      ),
    );
  }

  /// An open step, so no warning colour: the parent has not done anything wrong, they have not come to it yet.
  Widget _accountStep(BuildContext context, AppLocalizations l10n) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.radio_button_unchecked,
              size: 16, color: context.tokens.onSurfaceVariant),
          const SizedBox(width: AppSpace.xxs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.phoneSetupChildAccountTitle,
                    style: Theme.of(context).textTheme.labelLarge),
                Text(l10n.phoneSetupChildAccountChoose,
                    style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      );

  Widget _line(BuildContext context, IconData icon, Color color, String text) =>
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: AppSpace.xxs),
          Expanded(
              child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
        ],
      );

  Widget _featureChip(
      BuildContext context, AppLocalizations l10n, String key, String state) {
    final (icon, color) = switch (state) {
      'ready' => (Icons.check_circle, context.tokens.ok),
      'degraded' => (Icons.error_outline, context.tokens.warn),
      'not_supported' => (Icons.block, Theme.of(context).disabledColor),
      _ => (Icons.cancel_outlined, context.tokens.danger),
    };
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(
          AppSpace.sm, AppSpace.xs, AppSpace.sm, AppSpace.xs),
      decoration: BoxDecoration(
        color: context.tokens.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: context.tokens.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: AppSpace.xs),
          Flexible(
            child: Text(
              '${_featureLabel(l10n, key)} · ${_stateLabel(l10n, state)}',
              style: Theme.of(context).textTheme.labelLarge ??
                  Theme.of(context).textTheme.bodySmall,
              softWrap: true,
            ),
          ),
        ],
      ),
    );
  }

  /// The three kinds `PROFILE_KINDS` has, deduped and in a stable order, skipping `others == 0`.
  List<String> _profileKinds(DeviceProfiles? profiles) {
    if (profiles == null || profiles.others < 1) return const [];
    const order = ['clone', 'work', 'secure_folder', 'other'];
    final known = order.where(profiles.kinds.contains).toList();
    // `others >= 1` with no kind we can name — an empty `kinds`, or a kind added after this build — is still
    // another space, and saying nothing would read as "nothing to see" (#552 review, point 2).
    return known.isEmpty ? const ['other'] : known;
  }

  String _profileText(AppLocalizations l10n, String kind) => switch (kind) {
        'clone' => l10n.phoneSetupOtherSpaceClone,
        'work' => l10n.phoneSetupOtherSpaceWork,
        _ => l10n.phoneSetupOtherSpaceOther,
      };

  String _featureLabel(AppLocalizations l10n, String key) => switch (key) {
        'lock_screen' => l10n.phoneSetupFeatureLockScreen,
        'pause_screen' => l10n.phoneSetupFeaturePauseScreen,
        'app_blocking' => l10n.phoneSetupFeatureAppBlocking,
        'screen_time' => l10n.phoneSetupFeatureScreenTime,
        'web_filter' => l10n.phoneSetupFeatureWebFilter,
        'pause_internet' => l10n.phoneSetupFeaturePauseInternet,
        'location' => l10n.phoneSetupFeatureLocation,
        'uninstall_guard' => l10n.phoneSetupFeatureUninstallGuard,
        'notification_scan' => l10n.phoneSetupFeatureNotificationScan,
        'call_sms_log' => l10n.phoneSetupFeatureCallSmsLog,
        'child_account_admin' => l10n.phoneSetupFeatureChildAccountAdmin,
        // A newer agent naming a feature this build of the app does not know: show the wire key rather than
        // dropping the row, so the parent sees that something is reported.
        _ => key,
      };

  String _stateLabel(AppLocalizations l10n, String state) => switch (state) {
        'ready' => l10n.phoneSetupStateReady,
        'degraded' => l10n.phoneSetupStateDegraded,
        'not_supported' => l10n.phoneSetupStateNotSupported,
        _ => l10n.phoneSetupStateUnavailable,
      };

  static String grantLabel(AppLocalizations l10n, String key) => switch (key) {
        'accessibility' => l10n.grantAccessibility,
        'usage_access' => l10n.grantUsageAccess,
        'overlay' => l10n.grantOverlay,
        'device_admin' => l10n.grantDeviceAdmin,
        'web_filter' => l10n.grantWebFilter,
        'location' => l10n.grantLocation,
        'private_dns' => l10n.grantPrivateDns,
        'battery' => l10n.grantBattery,
        'usb_debugging' => l10n.grantUsbDebugging,
        'notification_listener' => l10n.grantNotificationListener,
        'install_updates' => l10n.grantInstallUpdates,
        'notifications' => l10n.grantNotifications,
        'full_screen_intent' => l10n.grantFullScreenIntent,
        'miui_popup' => l10n.grantMiuiPopup,
        'family_controls' => l10n.grantFamilyControls,
        'background_refresh' => l10n.grantBackgroundRefresh,
        _ => key,
      };
}

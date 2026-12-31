import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/notification_levels_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/alerts_off_banner.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';

/// Settings > Notifications (Karim, 3 Dec 2026, for the Monday test).
///
/// One row per alert category, most serious first, in two groups (Safety, Activity). Each row has:
/// - a switch: on = this phone notifies; off = "In the app only" (the alert is still listed in Alerts);
/// - when on, a two-part choice: "Sound" (lock screen, banner, sound) or "Silent" (no sound, still listed).
///
/// So any change is one tap (the switch) or two (switch + style). SOS and protection alerts are locked on
/// and say why. Turning off or silencing a high-risk category ([kConfirmOffCategories]) asks first, with
/// Cancel as the default.
///
/// Labels reuse the approved alert-category names (`alertCategory*`), so the words match the Alerts list.
class NotificationLevelsScreen extends ConsumerWidget {
  const NotificationLevelsScreen({super.key});

  static const _safety = {
    'sos',
    'tamper',
    'self_harm',
    'helpline_visit',
    'grooming',
    'cyberbullying',
    'ai_concern',
    'social_concern',
    'gaming_chat',
    'unknown_contact',
  };

  static IconData iconFor(String category) => switch (category) {
        'sos' => Icons.sos_outlined,
        'tamper' => Icons.shield_outlined,
        'device_pin_reset' => Icons.pin_outlined,
        'self_harm' => Icons.health_and_safety_outlined,
        'helpline_visit' => Icons.support_outlined,
        'grooming' => Icons.report_outlined,
        'cyberbullying' => Icons.sentiment_dissatisfied_outlined,
        'ai_concern' => Icons.psychology_outlined,
        'social_concern' => Icons.forum_outlined,
        'gaming_chat' => Icons.sports_esports_outlined,
        'unknown_contact' => Icons.person_search_outlined,
        'web_threat' => Icons.public_off_outlined,
        'suggestive_site' => Icons.language_outlined,
        'app_blocked' => Icons.block_outlined,
        'install_request' => Icons.get_app_outlined,
        // #1066 Part E: a used app, not a download request — same family, different event.
        'app_first_used' => Icons.play_circle_outline,
        'update_declined' => Icons.system_update_alt_outlined,
        'vpn_detected' => Icons.vpn_lock_outlined,
        'screen_time_exceeded' => Icons.hourglass_bottom_outlined,
        'geofence' => Icons.place_outlined,
        'device_restarted' => Icons.restart_alt_outlined,
        'child_deleted' => Icons.person_remove_outlined,
        'after_restore' => Icons.settings_backup_restore_outlined,
        _ => Icons.notifications_outlined,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(notificationLevelsProvider);
    final notifier = ref.read(notificationLevelsProvider.notifier);
    final theme = Theme.of(context);

    Widget body;
    if (state.loading && state.levels.isEmpty && !state.loadFailed) {
      body = const Center(child: CircularProgressIndicator());
    } else if (state.loadFailed && state.levels.isEmpty) {
      body = ErrorRetryView(message: l10n.notifyLevelsLoadFailed, onRetry: notifier.load);
    } else {
      final safety = state.categories.where(_safety.contains).toList();
      final activity = state.categories.where((c) => !_safety.contains(c)).toList();

      Widget group(String heading, List<String> categories) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.lg, AppSpace.lg, AppSpace.xs),
                child: Semantics(header: true, child: Text(heading, style: theme.textTheme.titleSmall)),
              ),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                // Otherwise a screen reader reads the words of all its rows in one go.
                semanticContainer: false,
                child: Column(
                  children: [
                    for (var i = 0; i < categories.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _CategoryRow(category: categories[i]),
                    ],
                  ],
                ),
              ),
            ],
          );

      body = ListView(
        key: const ValueKey('notifyLevelsList'),
        padding: const EdgeInsets.only(bottom: AppSpace.xl),
        children: [
          // Fable review: never promise "with sound" when nothing will arrive. The phone's own switch first
          // (the shared Home banner, #1173), then the family-wide mute, then a guardian without alerts.
          const AlertsOffBanner(
            margin: EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.md, AppSpace.lg, 0),
          ),
          if (!state.receivesAlerts)
            _Notice(key: const ValueKey('notifyLevelsNoAlertAccess'), text: l10n.notifyLevelsNoAlertAccess)
          else if (state.familyPushMuted)
            _Notice(key: const ValueKey('notifyLevelsFamilyMuted'), text: l10n.notifyLevelsFamilyMuted),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.md, AppSpace.lg, 0),
            child: Text(l10n.notifyLevelsIntro, style: theme.textTheme.bodyMedium),
          ),
          if (safety.isNotEmpty) group(l10n.notifyLevelsGroupSafety, safety),
          if (activity.isNotEmpty) group(l10n.notifyLevelsGroupActivity, activity),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.notifyLevelsTitle)),
      body: SafeArea(child: body),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.md, AppSpace.lg, 0),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 20, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ],
        ),
      ),
    );
  }
}

class _CategoryRow extends ConsumerWidget {
  const _CategoryRow({required this.category});
  final String category;

  Future<void> _set(BuildContext context, WidgetRef ref, NotificationLevel level) async {
    final ok = await ref.read(notificationLevelsProvider.notifier).setLevel(category, level);
    if (!ok && context.mounted) {
      showErrorSnackBar(context, context.l10n.saveFailed, onRetry: () => _set(context, ref, level));
    }
  }

  /// Lowering a high-risk category (off, or silent) asks first, Cancel focused (Fable review: "Silent" on
  /// self-harm must not be one unconfirmed tap either).
  Future<void> _lower(BuildContext context, WidgetRef ref, NotificationLevel level) async {
    if (kConfirmOffCategories.contains(category)) {
      final l10n = context.l10n;
      final name = l10n.alertCategory(category);
      final off = level == NotificationLevel.appOnly;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: ValueKey(off ? 'notifyLevelsOffDialog-$category' : 'notifyLevelsQuietDialog-$category'),
          // Large text on a small phone doesn't fit: the title and the text scroll together above the buttons.
          scrollable: true,
          title: Text(off ? l10n.notifyLevelsOffConfirmTitle(name) : l10n.notifyLevelsQuietConfirmTitle(name)),
          content: Text(off ? l10n.notifyLevelsOffConfirmBody : l10n.notifyLevelsQuietConfirmBody),
          actions: [
            TextButton(
              key: const ValueKey('notifyLevelsOffCancel'),
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel),
            ),
            TextButton(
              key: const ValueKey('notifyLevelsOffConfirm'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(off ? l10n.notifyLevelsOffConfirm : l10n.notifyLevelsQuietConfirm),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    await _set(context, ref, level);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final state = ref.watch(notificationLevelsProvider);
    final level = state.levelOf(category);
    final locked = state.isLocked(category);
    final on = level != NotificationLevel.appOnly;
    final label = l10n.alertCategory(category);
    final compact =
        MediaQuery.textScalerOf(context).scale(1.0) >= 1.3 || MediaQuery.sizeOf(context).width < 360;

    final String hint = locked
        ? l10n.notifyLevelLocked
        : switch (level) {
            NotificationLevel.alert => l10n.notifyLevelAlertHint,
            NotificationLevel.quiet => l10n.notifyLevelQuietHint,
            NotificationLevel.appOnly => l10n.notifyLevelAppOnlyHint,
          };
    final hintStyle = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    final large = isLargeText(context);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodyLarge),
        const SizedBox(height: AppSpace.xxs),
        Text(hint, style: hintStyle),
      ],
    );

    return Padding(
      key: ValueKey('notifyLevelsRow-$category'),
      padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.sm, AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // For a screen reader the name, its explanation and the switch are one row.
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Beside the picture and the switch long words break at large text, so there they stand below.
                Row(
                  children: [
                    Icon(NotificationLevelsScreen.iconFor(category), color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: AppSpace.md),
                    Expanded(child: large ? const SizedBox.shrink() : words),
                    if (locked)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: AppSpace.md),
                        child: Icon(Icons.lock_outline, size: 20, color: theme.colorScheme.onSurfaceVariant),
                      )
                    else
                      Switch(
                        key: ValueKey('notifyLevelsSwitch-$category'),
                        value: on,
                        onChanged: (value) => value
                            ? _set(context, ref, NotificationLevel.alert)
                            : _lower(context, ref, NotificationLevel.appOnly),
                      ),
                  ],
                ),
                if (large) words,
              ],
            ),
          ),
          if (!locked && on)
            // Fable review: 15 identical "Sound / Silent" pairs need their category in the spoken label.
            Semantics(
              container: true,
              label: label,
              child: Padding(
                // UI/UX Bureau (#1512, 01:27 UAE): at large text or a narrow phone the label must not break
                // mid-word, so the control drops its icons and the indent and takes the card's full width.
                padding: EdgeInsetsDirectional.fromSTEB(compact ? 0 : 36, AppSpace.sm, AppSpace.sm, 0),
                child: LayoutBuilder(builder: (context, constraints) {
                  // The two are as wide as the longer one; where that does not fit they stand below each other.
                  final room = constraints.maxWidth / 2 - 2 * AppSpace.md;
                  final beside = [l10n.notifyLevelAlert, l10n.notifyLevelQuiet]
                      .every((name) => fitsOnOneLine(context, name, theme.textTheme.labelLarge, room));
                  return SegmentedButton<NotificationLevel>(
                    key: ValueKey('notifyLevelsStyle-$category'),
                    direction: beside || !large ? Axis.horizontal : Axis.vertical,
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: NotificationLevel.alert,
                        icon: compact ? null : const Icon(Icons.notifications_active_outlined, size: 18),
                        label: Text(l10n.notifyLevelAlert),
                      ),
                      ButtonSegment(
                        value: NotificationLevel.quiet,
                        icon: compact ? null : const Icon(Icons.notifications_paused_outlined, size: 18),
                        label: Text(l10n.notifyLevelQuiet),
                      ),
                    ],
                    selected: {level},
                    onSelectionChanged: (selection) => selection.first == NotificationLevel.quiet
                        ? _lower(context, ref, NotificationLevel.quiet)
                        : _set(context, ref, selection.first),
                  );
                }),
              ),
            ),
        ],
      ),
    );
  }
}

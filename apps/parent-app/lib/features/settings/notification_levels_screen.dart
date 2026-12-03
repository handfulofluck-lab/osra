import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/notification_levels_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';

/// Settings > Notifications (Karim, 3 Dec 2026, for the Monday test).
///
/// One row per alert category, most serious first, in two groups (Safety, Activity). Each row has:
/// - a switch: on = this phone notifies; off = "In the app only" (the alert is still listed in Alerts);
/// - when on, a two-part choice: "Lock screen" (sound + banner) or "Silent" (notification list only).
///
/// So any change is one tap (the switch) or two (switch + style). SOS and protection alerts are locked on
/// and say why. Turning off a high-risk category (self-harm, grooming, bullying, AI concern, unknown contact)
/// asks first, with Cancel as the default.
///
/// Labels reuse the approved alert-category names (`alertCategory*`), so the words match the Alerts list.
class NotificationLevelsScreen extends ConsumerWidget {
  const NotificationLevelsScreen({super.key});

  static const _safety = {
    'sos',
    'tamper',
    'self_harm',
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
        'self_harm' => Icons.health_and_safety_outlined,
        'grooming' => Icons.report_outlined,
        'cyberbullying' => Icons.sentiment_dissatisfied_outlined,
        'ai_concern' => Icons.psychology_outlined,
        'social_concern' => Icons.forum_outlined,
        'gaming_chat' => Icons.sports_esports_outlined,
        'unknown_contact' => Icons.person_search_outlined,
        'web_threat' => Icons.public_off_outlined,
        'app_blocked' => Icons.block_outlined,
        'install_request' => Icons.get_app_outlined,
        'vpn_detected' => Icons.vpn_lock_outlined,
        'screen_time_exceeded' => Icons.hourglass_bottom_outlined,
        'geofence' => Icons.place_outlined,
        'device_restarted' => Icons.restart_alt_outlined,
        'child_deleted' => Icons.person_remove_outlined,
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

class _CategoryRow extends ConsumerWidget {
  const _CategoryRow({required this.category});
  final String category;

  Future<void> _set(BuildContext context, WidgetRef ref, NotificationLevel level) async {
    final ok = await ref.read(notificationLevelsProvider.notifier).setLevel(category, level);
    if (!ok && context.mounted) {
      showErrorSnackBar(context, context.l10n.saveFailed, onRetry: () => _set(context, ref, level));
    }
  }

  Future<void> _turnOff(BuildContext context, WidgetRef ref) async {
    if (kConfirmOffCategories.contains(category)) {
      final l10n = context.l10n;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: ValueKey('notifyLevelsOffDialog-$category'),
          title: Text(l10n.notifyLevelsOffConfirmTitle(l10n.alertCategory(category))),
          content: Text(l10n.notifyLevelsOffConfirmBody),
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
              child: Text(l10n.notifyLevelsOffConfirm),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    await _set(context, ref, NotificationLevel.appOnly);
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

    final String hint = locked
        ? l10n.notifyLevelLocked
        : switch (level) {
            NotificationLevel.alert => l10n.notifyLevelAlertHint,
            NotificationLevel.quiet => l10n.notifyLevelQuietHint,
            NotificationLevel.appOnly => l10n.notifyLevelAppOnlyHint,
          };
    final hintStyle = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    return Padding(
      key: ValueKey('notifyLevelsRow-$category'),
      padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.sm, AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(NotificationLevelsScreen.iconFor(category), color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: theme.textTheme.bodyLarge),
                    const SizedBox(height: AppSpace.xxs),
                    Text(hint, style: hintStyle),
                  ],
                ),
              ),
              if (locked)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: AppSpace.md),
                  child: Icon(Icons.lock_outline, size: 20, color: theme.colorScheme.onSurfaceVariant),
                )
              else
                Semantics(
                  label: label,
                  child: Switch(
                    key: ValueKey('notifyLevelsSwitch-$category'),
                    value: on,
                    onChanged: (value) =>
                        value ? _set(context, ref, NotificationLevel.alert) : _turnOff(context, ref),
                  ),
                ),
            ],
          ),
          if (!locked && on)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(36, AppSpace.sm, AppSpace.sm, 0),
              child: SegmentedButton<NotificationLevel>(
                key: ValueKey('notifyLevelsStyle-$category'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: NotificationLevel.alert,
                    icon: const Icon(Icons.notifications_active_outlined, size: 18),
                    label: Text(l10n.notifyLevelAlert),
                  ),
                  ButtonSegment(
                    value: NotificationLevel.quiet,
                    icon: const Icon(Icons.notifications_paused_outlined, size: 18),
                    label: Text(l10n.notifyLevelQuiet),
                  ),
                ],
                selected: {level},
                onSelectionChanged: (selection) => _set(context, ref, selection.first),
              ),
            ),
        ],
      ),
    );
  }
}

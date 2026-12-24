import 'package:flutter/material.dart';

import '../../app_messenger.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

enum AlertsMenuAction { markAllRead }

/// The ⋮ overflow menu in the Alerts AppBar.
///
/// The screen chooses the current child scope and provides the read action.
class AlertsOverflowMenu extends StatelessWidget {
  const AlertsOverflowMenu({
    super.key,
    required this.markAllReadLabel,
    required this.canMarkAllRead,
    required this.onMarkAllRead,
  });

  final String markAllReadLabel;
  final bool canMarkAllRead;
  final VoidCallback onMarkAllRead;

  @override
  Widget build(BuildContext context) {
    final color = canMarkAllRead ? null : Theme.of(context).disabledColor;
    return PopupMenuButton<AlertsMenuAction>(
      key: const ValueKey('alerts-overflow-menu'),
      icon: const Icon(Icons.more_vert),
      onSelected: (_) => onMarkAllRead(),
      itemBuilder: (context) => [
        PopupMenuItem<AlertsMenuAction>(
          key: const ValueKey('alerts-menu-mark-all-read'),
          value: AlertsMenuAction.markAllRead,
          enabled: canMarkAllRead,
          child: Row(
            children: [
              Icon(Icons.done_all, size: 20, color: color),
              const SizedBox(width: AppSpace.sm),
              Flexible(
                child: Text(markAllReadLabel, style: TextStyle(color: color)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The 6 s snackbar a ⋮ action ends with, carrying the app's one Undo label.
void showAlertsMenuSnackBar(
  BuildContext context, {
  required String message,
  required VoidCallback onUndo,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  // A second action replaces the first result instead of queueing behind it for six seconds.
  // #1714: it also times out after its 6 s and leaves with the Alerts screen.
  showUndoSnackBar(
    messenger,
    duration: const Duration(seconds: 6),
    message: message,
    undoLabel: context.l10n.undo,
    onUndo: onUndo,
  );
}

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// The two actions the Alerts screen's ⋮ menu offers (epic #1305, work item 9).
enum AlertsMenuAction { markAllRead, dismissAll }

/// The ⋮ overflow menu in the Alerts AppBar.
///
/// The screen owns what the actions act on — the current child chip and the current tab — and
/// passes the labels, the two enabled flags and the callbacks. Disabled items stay visible: the
/// parent can still see both actions and read why one of them is unavailable.
class AlertsOverflowMenu extends StatelessWidget {
  const AlertsOverflowMenu({
    super.key,
    required this.markAllReadLabel,
    required this.dismissAllLabel,
    required this.canMarkAllRead,
    required this.canDismissAll,
    required this.onMarkAllRead,
    required this.onDismissAll,
  });

  final String markAllReadLabel;
  final String dismissAllLabel;
  final bool canMarkAllRead;
  final bool canDismissAll;
  final VoidCallback onMarkAllRead;
  final VoidCallback onDismissAll;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<AlertsMenuAction> item({
      required Key key,
      required AlertsMenuAction value,
      required IconData icon,
      required String label,
      required bool enabled,
    }) {
      // PopupMenuItem does not grey its child on its own, and a menu row the parent cannot use must
      // read that way at a glance.
      final color = enabled ? null : Theme.of(context).disabledColor;
      return PopupMenuItem<AlertsMenuAction>(
        key: key,
        value: value,
        enabled: enabled,
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: AppSpace.sm),
            Flexible(
              child: Text(label, style: TextStyle(color: color)),
            ),
          ],
        ),
      );
    }

    return PopupMenuButton<AlertsMenuAction>(
      key: const ValueKey('alerts-overflow-menu'),
      icon: const Icon(Icons.more_vert),
      onSelected: (action) => switch (action) {
        AlertsMenuAction.markAllRead => onMarkAllRead(),
        AlertsMenuAction.dismissAll => onDismissAll(),
      },
      itemBuilder: (context) => [
        item(
          key: const ValueKey('alerts-menu-mark-all-read'),
          value: AlertsMenuAction.markAllRead,
          icon: Icons.done_all,
          label: markAllReadLabel,
          enabled: canMarkAllRead,
        ),
        item(
          key: const ValueKey('alerts-menu-dismiss-all'),
          value: AlertsMenuAction.dismissAll,
          icon: Icons.clear_all,
          label: dismissAllLabel,
          enabled: canDismissAll,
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
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 6),
      content: Text(message),
      action: SnackBarAction(
        label: context.l10n.undo,
        onPressed: onUndo,
      ),
    ),
  );
}

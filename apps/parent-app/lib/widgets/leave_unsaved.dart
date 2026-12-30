import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'layout_helpers.dart';

/// #1221, #2550: asks once before unsaved choices are dropped. True when the parent chose to leave.
///
/// UI/UX Bureau (#1664): Stay is the default action, so it is the filled button and holds focus; leaving is the
/// deliberate, quieter choice.
Future<bool> confirmLeaveUnsaved(BuildContext context) async {
  final l10n = context.l10n;
  final leave = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('rules-discard-dialog'),
      scrollable: true,
      title: FittingDialogTitle(l10n.mfaCodesLeaveTitle),
      actions: [
        TextButton(
          key: const ValueKey('rules-discard-leave'),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.mfaCodesLeave),
        ),
        FilledButton(
          key: const ValueKey('rules-discard-stay'),
          autofocus: true,
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.mfaCodesStay),
        ),
      ],
    ),
  );
  return leave == true;
}

/// Puts [confirmLeaveUnsaved] in front of the system's Back and the arrow of the top bar while [unsaved] is true.
class LeaveUnsavedGuard extends StatefulWidget {
  final bool unsaved;

  /// Drops the choices, so that [unsaved] is false in the next frame and the page can close.
  final VoidCallback onDiscard;
  final Widget child;
  const LeaveUnsavedGuard({super.key, required this.unsaved, required this.onDiscard, required this.child});

  @override
  State<LeaveUnsavedGuard> createState() => _LeaveUnsavedGuardState();
}

class _LeaveUnsavedGuardState extends State<LeaveUnsavedGuard> {
  Future<void> _ask() async {
    if (!await confirmLeaveUnsaved(context) || !mounted) return;
    widget.onDiscard();
    // The pop must wait for the rebuild that turns `canPop` back on.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !widget.unsaved,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _ask();
        },
        child: widget.child,
      );
}

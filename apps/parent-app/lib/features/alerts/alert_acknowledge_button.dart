import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../app_messenger.dart';
import '../../l10n/l10n.dart';
import 'alert_review.dart';

export 'alert_review.dart' show acknowledgeAlertOnServer;

/// How long \"Undo\" stays offered after Mark as reviewed before the server is told (#1562).
const Duration kAckUndoWindow = Duration(seconds: 4);

/// The same window for a parent using TalkBack or VoiceOver, who cannot reach "Undo" in four seconds
/// (#1733, #1738, UI/UX Bureau). When it ends the snackbar leaves and the server is told.
const Duration kAckAccessibleUndoWindow = Duration(seconds: 30);

/// Clear, labelled "Mark as reviewed" button that disables and shows "Reviewed"
/// once pressed so a second press does nothing (#1515, #1292).
///
/// Kept as a plain [StatefulWidget] (reading [ProviderScope.containerOf] only on
/// tap when [onAckOverride] is null) so [AlertTile] tests without a wrapping
/// [ProviderScope] keep working unchanged.
class AlertAcknowledgeButton extends StatefulWidget {
  final Alert alert;
  final FutureOr<void> Function()? onAckOverride;
  final VoidCallback? onAcknowledged;
  final bool fullWidth;
  final Key? buttonKey;

  /// Another control on this screen is already sending the review (#1908).
  final bool reviewing;

  const AlertAcknowledgeButton({
    super.key,
    required this.alert,
    this.onAckOverride,
    this.onAcknowledged,
    this.fullWidth = false,
    this.buttonKey,
    this.reviewing = false,
  });

  @override
  State<AlertAcknowledgeButton> createState() => _AlertAcknowledgeButtonState();
}

class _AlertAcknowledgeButtonState extends State<AlertAcknowledgeButton> {
  bool _saving = false;
  late bool _acknowledged = widget.alert.acknowledged;

  @override
  void didUpdateWidget(AlertAcknowledgeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.alert.id != widget.alert.id ||
        (widget.alert.isSocialAlert &&
            oldWidget.alert.attemptCount != widget.alert.attemptCount)) {
      _acknowledged = widget.alert.acknowledged;
      _saving = false;
    } else if (widget.alert.acknowledged && !_acknowledged) {
      _acknowledged = true;
    }
  }

  /// UI/UX Bureau (#1562, 7447294404): one tap clears a safety alert for every parent, so it must be
  /// undoable. The alert reads "Reviewed" at once and a snackbar offers Undo for [kAckUndoWindow]
  /// ([kAckAccessibleUndoWindow] with a screen reader); the server is told only when the snackbar closes
  /// without Undo, which also happens at once when the app goes to the background (#1738). No API change.
  ///
  /// A social or gaming group can grow while the parent looks at it, and the server then refuses the
  /// review. Its button reads "Marking as reviewed…" until the server has confirmed (#1908).
  Future<void> _acknowledge() async {
    if (_saving ||
        _acknowledged ||
        widget.reviewing ||
        widget.alert.acknowledged) {
      return;
    }
    final l10n = context.l10n;
    final alert = widget.alert;
    final waits = alert.isSocialAlert;
    final override = widget.onAckOverride;
    final onAcknowledged = widget.onAcknowledged;
    final container = override == null
        ? ProviderScope.containerOf(context, listen: false)
        : null;
    final messenger = ScaffoldMessenger.maybeOf(context);
    // False once this button shows another alert, or a newer version of this one.
    bool isShown() =>
        mounted &&
        widget.alert.id == alert.id &&
        (!waits || widget.alert.attemptCount == alert.attemptCount);
    void show({required bool saving, required bool acknowledged}) {
      if (!isShown()) return;
      setState(() {
        _saving = saving;
        _acknowledged = acknowledged;
      });
    }

    show(saving: waits, acknowledged: !waits);

    Future<void> commit() async {
      if (waits && override == null) {
        // The alert's own screen: the footer shows the outcome.
        final outcome = await reviewAlert(container!, messenger, l10n, alert);
        final confirmed = outcome == AlertReviewOutcome.confirmed;
        show(saving: false, acknowledged: confirmed);
        if (confirmed) onAcknowledged?.call();
        return;
      }
      try {
        if (override != null) {
          await override();
        } else {
          await acknowledgeAlertOnServer(container!, alert);
        }
        show(saving: false, acknowledged: true);
        onAcknowledged?.call();
      } catch (e) {
        show(saving: false, acknowledged: false);
        if (messenger != null && messenger.mounted) {
          messenger.showSnackBar(
              SnackBar(content: Text(alertReviewErrorText(l10n, e, alert))));
        }
      }
    }

    if (messenger == null) {
      await commit();
      return;
    }
    // #1714: one "Reviewed" snackbar at a time. Reviewing the next alert, or leaving this screen,
    // closes this one as "not undone", so the review is saved and nothing replays on a later screen.
    final reason = await showUndoSnackBar(
      messenger,
      key: ValueKey('alertAckUndoSnack-${alert.id}'),
      message: waits ? l10n.alertReviewPending : l10n.alertReviewed,
      undoLabel: l10n.undo,
      duration: kAckUndoWindow,
      // #1738: nothing is sent until this closes, so it may not stay for ever and may not outlive the app
      // being put away. See [showUndoSnackBar].
      accessibleWindow: kAckAccessibleUndoWindow,
      onUndo: () {},
    ).closed;
    if (reason == SnackBarClosedReason.action) {
      show(saving: false, acknowledged: false);
      return;
    }
    await commit();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final done = _acknowledged || widget.alert.acknowledged;
    final busy = !done && (_saving || widget.reviewing);
    final label = done
        ? l10n.alertReviewed
        : busy
            ? l10n.alertReviewPending
            : l10n.alertMarkReviewed;
    final icon = busy
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            done ? Icons.check_circle_outline : Icons.check,
            size: 18,
          );
    final minSize = Size(
      widget.fullWidth ? double.infinity : kMinInteractiveDimension,
      48,
    );

    if (done) {
      return OutlinedButton.icon(
        key: widget.buttonKey,
        style: OutlinedButton.styleFrom(minimumSize: minSize),
        onPressed: null,
        icon: icon,
        label: Text(label, softWrap: true),
      );
    }

    if (widget.fullWidth) {
      return FilledButton.tonalIcon(
        key: widget.buttonKey,
        style: FilledButton.styleFrom(minimumSize: minSize),
        onPressed: busy ? null : _acknowledge,
        icon: icon,
        label: Text(label, softWrap: true),
      );
    }

    return OutlinedButton.icon(
      key: widget.buttonKey,
      style: OutlinedButton.styleFrom(minimumSize: minSize),
      onPressed: busy ? null : _acknowledge,
      icon: icon,
      label: Text(label, softWrap: true),
    );
  }
}

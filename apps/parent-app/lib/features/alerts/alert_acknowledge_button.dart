import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../app_messenger.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/social_provider.dart';

/// How long \"Undo\" stays offered after Mark as reviewed before the server is told (#1562).
const Duration kAckUndoWindow = Duration(seconds: 4);

/// The same window for a parent using TalkBack or VoiceOver, who cannot reach "Undo" in four seconds
/// (#1733, #1738, UI/UX Bureau). When it ends the snackbar leaves and the server is told.
const Duration kAckAccessibleUndoWindow = Duration(seconds: 30);

/// Calls `POST /v1/alerts/:id/ack` and invalidates every alert/home cache on
/// [container] so every parent's Home card and detail view clears immediately
/// (#1515, #1292).
Future<void> acknowledgeAlertOnServer(
  ProviderContainer container,
  Alert alert, {
  bool Function()? isCurrent,
}) async {
  final alertId = alert.id;
  try {
    await container.read(apiClientProvider).raw.post(
          '/v1/alerts/$alertId/ack',
          data: alert.isSocialAlert ? {'seenCount': alert.attemptCount} : null,
        );
  } on DioException catch (e) {
    if (isCurrent?.call() == false) return;
    if (alert.isSocialAlert && e.response?.statusCode == 409) {
      // #1905: a newer line needs review. Refresh without recording any local clearance.
      container.invalidate(socialEventsProvider(alert.childId));
      _refreshAlertCaches(container, alertId);
    }
    rethrow;
  }
  // A sign-out during the write must not publish the old parent's response
  // to the next session's caches.
  if (isCurrent?.call() == false) return;
  container.read(lastAcknowledgedAlertProvider.notifier).update(
        (prev) => (alertId: alertId, seq: (prev?.seq ?? 0) + 1),
      );
  container.read(alertsSeenProvider.notifier).markAcknowledged(alertId);
  _refreshAlertCaches(container, alertId);
}

void _refreshAlertCaches(ProviderContainer container, String alertId) {
  container.invalidate(alertByIdProvider(alertId));
  container.invalidate(unacknowledgedAlertsProvider);
  container.invalidate(unacknowledgedCountProvider);
  container.invalidate(alertsProvider);
  container.invalidate(familyProvider);
}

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

  const AlertAcknowledgeButton({
    super.key,
    required this.alert,
    this.onAckOverride,
    this.onAcknowledged,
    this.fullWidth = false,
    this.buttonKey,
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
  Future<void> _acknowledge() async {
    if (_saving || _acknowledged || widget.alert.acknowledged) return;
    final l10n = context.l10n;
    final alert = widget.alert;
    final alertId = alert.id;
    final override = widget.onAckOverride;
    final onAcknowledged = widget.onAcknowledged;
    final container = override == null
        ? ProviderScope.containerOf(context, listen: false)
        : null;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _acknowledged = true);

    Future<void> commit() async {
      try {
        if (override != null) {
          await override();
        } else {
          await acknowledgeAlertOnServer(container!, alert);
        }
        onAcknowledged?.call();
      } catch (e) {
        if (mounted) setState(() => _acknowledged = false);
        messenger?.showSnackBar(SnackBar(
          content:
              Text(friendlyErrorText(l10n, e, () => l10n.acknowledgeFailed)),
        ));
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
      key: ValueKey('alertAckUndoSnack-$alertId'),
      message: l10n.alertReviewed,
      undoLabel: l10n.undo,
      duration: kAckUndoWindow,
      // #1738: nothing is sent until this closes, so it may not stay for ever and may not outlive the app
      // being put away. See [showUndoSnackBar].
      accessibleWindow: kAckAccessibleUndoWindow,
      onUndo: () {},
    ).closed;
    if (reason == SnackBarClosedReason.action) {
      if (mounted) setState(() => _acknowledged = false);
      return;
    }
    await commit();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final done = _acknowledged || widget.alert.acknowledged;
    final label = done ? l10n.alertReviewed : l10n.alertMarkReviewed;
    final icon = _saving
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
        onPressed: _saving ? null : _acknowledge,
        icon: icon,
        label: Text(label, softWrap: true),
      );
    }

    return OutlinedButton.icon(
      key: widget.buttonKey,
      style: OutlinedButton.styleFrom(minimumSize: minSize),
      onPressed: _saving ? null : _acknowledge,
      icon: icon,
      label: Text(label, softWrap: true),
    );
  }
}

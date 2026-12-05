import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../widgets/error_retry_view.dart';

/// Calls `POST /v1/alerts/:id/ack` and invalidates every alert/home cache on
/// [container] so every parent's Home card and detail view clears immediately
/// (#1515, #1292).
Future<void> acknowledgeAlertOnServer(
  ProviderContainer container,
  String alertId,
) async {
  await container.read(apiClientProvider).raw.post('/v1/alerts/$alertId/ack');
  container.read(alertsSeenProvider.notifier).markAcknowledged(alertId);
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
    if (oldWidget.alert.id != widget.alert.id) {
      _acknowledged = widget.alert.acknowledged;
      _saving = false;
    } else if (widget.alert.acknowledged && !_acknowledged) {
      _acknowledged = true;
    }
  }

  Future<void> _acknowledge() async {
    if (_saving || _acknowledged || widget.alert.acknowledged) return;
    final l10n = context.l10n;
    final alertId = widget.alert.id;
    final override = widget.onAckOverride;
    final container = override == null
        ? ProviderScope.containerOf(context, listen: false)
        : null;
    setState(() => _saving = true);
    try {
      if (override != null) {
        await override();
      } else {
        await acknowledgeAlertOnServer(container!, alertId);
      }
      if (!mounted) return;
      setState(() => _acknowledged = true);
      widget.onAcknowledged?.call();
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.acknowledgeFailed),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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

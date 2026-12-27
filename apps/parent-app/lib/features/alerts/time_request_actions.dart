import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../children/child_platform.dart';
import 'app_alert_presentation.dart';

const timeRequestActionsEnabled = bool.fromEnvironment(
  'OSRA_UX_P20',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);
const _actionSize = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(48, 48)),
);

/// The one-line receipt for an answered daily-limit time request ("You gave 15 more minutes",
/// "Sarah already gave 30 minutes today", ...). Shared by the receipt in the Alerts tab and the
/// confirmation Home shows when it removes the answered card (Karim, 6 Dec 2026).
String timeRequestReceiptText(
  AppLocalizations l10n,
  TimeRequestResolution? receipt, {
  bool expired = false,
}) {
  final minutes = receipt?.grantedMinutes;
  final actor = firstStrongIsolate(receipt?.actorName ?? '');
  return switch ((receipt?.decidedByViewer, minutes)) {
    (true, null) => l10n.timeRequestDeclinedByYou,
    (true, final int granted) => expired
        ? l10n.timeRequestGrantedEarlierByYou(granted)
        : l10n.timeRequestGrantedByYou(granted),
    (_, _) when receipt == null || receipt.actorName.isEmpty =>
      l10n.accessRequestHandled,
    (_, null) => l10n.timeRequestDeclinedBy(actor),
    (_, final int granted) => expired
        ? l10n.timeRequestGrantedEarlierBy(actor, granted)
        : l10n.timeRequestGrantedBy(actor, granted),
  };
}

String timeRequestExpiredText(AppLocalizations l10n, Alert alert) {
  final date = formatTimeRequestDay(alert.timeRequestDay, l10n.localeName);
  return date != null
      ? l10n.timeRequestExpiredOnDate(date)
      : l10n.timeRequestExpired;
}

class TimeRequestActions extends ConsumerStatefulWidget {
  final Alert alert;
  final ValueChanged<Alert>? onResolved;

  const TimeRequestActions({super.key, required this.alert, this.onResolved});

  @override
  ConsumerState<TimeRequestActions> createState() => _TimeRequestActionsState();
}

class _TimeRequestActionsState extends ConsumerState<TimeRequestActions> {
  bool _saving = false;
  bool _failed = false;
  bool _declining = false;
  Alert? _completed;

  Future<void> _submit(int? minutes) async {
    if (_saving ||
        _completed != null ||
        widget.alert.acknowledged ||
        widget.alert.timeRequestExpired) {
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final alert = widget.alert;
    setState(() {
      _saving = true;
      _failed = false;
      _declining = minutes == null;
    });
    try {
      final response = await container.read(apiClientProvider).raw.post(
        '/v1/alerts/${Uri.encodeComponent(alert.id)}/time-decision',
        data: {
          'action': minutes == null ? 'decline' : 'grant',
          if (minutes != null) 'minutes': minutes,
        },
      );
      final payload = response.data;
      final receipt = TimeRequestResolution.fromJson(
        payload is Map ? payload['resolution'] : null,
        ownSubmission: true,
      );
      if (receipt == null) {
        if (mounted) setState(() => _failed = true);
      } else {
        _complete(container, alert, receipt);
      }
    } on DioException catch (e) {
      final payload = e.response?.data;
      if (e.response?.statusCode == 409 &&
          payload is Map &&
          payload['error'] == 'time_request_already_resolved') {
        _complete(
          container,
          alert,
          TimeRequestResolution.fromJson(payload['resolution']),
        );
      } else if (e.response?.statusCode == 409 &&
          payload is Map &&
          payload['error'] == 'time_request_expired') {
        final rawDay = payload['timeRequestDay'];
        final day = rawDay is String && rawDay.trim().isNotEmpty
            ? rawDay.trim()
            : alert.timeRequestDay;
        _markExpired(container, alert, day);
      } else if (mounted) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _markExpired(
    ProviderContainer container,
    Alert alert,
    String? timeRequestDay,
  ) {
    final updated = alert.copyWith(
      timeRequestDay: timeRequestDay,
      timeRequestExpired: true,
    );
    container.invalidate(alertsProvider);
    container.invalidate(unacknowledgedAlertsProvider);
    container.invalidate(unacknowledgedCountProvider);
    if (!mounted) return;
    if (widget.alert.id == alert.id) setState(() => _completed = updated);
    widget.onResolved?.call(updated);
  }

  void _complete(
    ProviderContainer container,
    Alert alert,
    TimeRequestResolution? receipt,
  ) {
    final updated = alert.copyWith(
      acknowledged: true,
      updatedAt: receipt?.resolvedAt,
      timeRequestResolution: receipt,
    );
    // #1532: invalidate rules/family/alerts on the captured ProviderContainer
    // before checking `mounted` so a mid-await WS unmount never skips refresh.
    container.read(alertsSeenProvider.notifier).markAcknowledged(alert.id, reviewed: alert);
    container.invalidate(alertsProvider);
    container.invalidate(unacknowledgedAlertsProvider);
    container.invalidate(unacknowledgedCountProvider);
    if (receipt?.grantedMinutes != null) {
      final devices =
          container.read(familyProvider).valueOrNull?.devicesFor(alert.childId);
      container.invalidate(rulesProvider(alert.childId));
      container.invalidate(familyProvider);
      for (final device in devices ?? const <Device>[]) {
        container.invalidate(deviceCommandHistoryProvider(device.id));
      }
    }
    if (!mounted) return;
    if (widget.alert.id == alert.id) setState(() => _completed = updated);
    widget.onResolved?.call(updated);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final alert = _completed ?? widget.alert;
    final receipt = alert.timeRequestResolution;
    if (alert.acknowledged || receipt != null) {
      final message = timeRequestReceiptText(
        l10n,
        receipt,
        expired: alert.timeRequestExpired,
      );
      final localTime = receipt == null
          ? null
          : formatTimeRequestTimestamp(
              context,
              receipt.resolvedAt,
              now: ref.watch(clockProvider)(),
              forceDate: alert.timeRequestExpired,
            );
      return Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, key: const ValueKey('time-request-receipt')),
            if (localTime != null) Text(l10n.timeRequestDecidedAt(localTime)),
          ],
        ),
      );
    }
    if (alert.timeRequestExpired) {
      return Semantics(
        liveRegion: true,
        child: Text(
          timeRequestExpiredText(l10n, alert),
          key: const ValueKey('time-request-expired'),
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: context.tokens.onSurfaceVariant),
        ),
      );
    }

    final family = ref.watch(familyProvider).valueOrNull;
    final parent = family?.parent;
    final device =
        family?.devices.where((d) => d.id == alert.deviceId).firstOrNull;
    // #1787: an iPhone whose Screen Time is running takes the grant like Android does.
    if (device != null && !canGrantTimeOn(device)) {
      return Text(l10n.phoneSetupStateUnavailable);
    }
    final canDecide = parent != null &&
        (parent.role == 'owner' ||
            (parent.permissions.contains('alerts') &&
                parent.permissions.contains('rules')));
    if (!canDecide) return Text(l10n.readPermissionRequired);

    // Enlarged, the answers stand one under the other like "Allow" and "Keep blocked".
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final buttons = [
      // #1577: the child may ask for an hour; grant it alongside the two short options.
      for (final minutes in [15, 30, 60])
        FilledButton.tonal(
          key: ValueKey('time-request-grant-$minutes'),
          style: _actionSize,
          onPressed: _saving ? null : () => _submit(minutes),
          child:
              Text(l10n.timeRequestGrant(ltrIsolate(normalizeDigits('$minutes')))),
        ),
      OutlinedButton(
        key: const ValueKey('time-request-decline'),
        style: _actionSize,
        onPressed: _saving ? null : () => _submit(null),
        child: Text(l10n.timeRequestDecline),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_failed)
          Semantics(
            liveRegion: true,
            child: Text(_declining ? l10n.acknowledgeFailed : l10n.bonusFailed),
          ),
        if (stacked)
          for (final (i, button) in buttons.indexed) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            SizedBox(width: double.infinity, child: button),
          ]
        else
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: buttons,
          ),
      ],
    );
  }
}

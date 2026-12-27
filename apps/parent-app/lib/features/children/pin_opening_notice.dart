import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';
import '../../theme/app_tokens.dart';
import '../alerts/app_alert_presentation.dart' show formatTimeRequestTimestamp;

/// What the box says about a phone that was opened with the parent PIN (#2248).
enum PinOpeningState { none, open, unconfirmed, lockedAgain }

/// How long after its end a phone has to report before the app stops saying "Open until".
const kPinReturnGrace = Duration(minutes: 5);

/// "Locked again at" is news for a day. An iPhone Lock is over by then, and nothing tells the app so.
const kLockedAgainShownFor = Duration(hours: 24);

PinOpeningState pinOpeningState(PinOpening? opening, DateTime now) {
  if (opening == null) return PinOpeningState.none;
  final lockedAt = opening.lockedAgainAt, until = opening.openUntil;
  if (lockedAt != null) {
    return now.isBefore(lockedAt.add(kLockedAgainShownFor)) ? PinOpeningState.lockedAgain : PinOpeningState.none;
  }
  return until == null || now.isBefore(until.add(kPinReturnGrace)) ? PinOpeningState.open : PinOpeningState.unconfirmed;
}

/// "Open until 18:20" in the reader's 12 or 24 hour clock, or that only a parent locks it again.
String pinOpenUntilText(BuildContext context, DateTime? until, {DateTime? now}) => until == null
    ? context.l10n.pinOpenUntilParentLocks
    : context.l10n.pinOpenUntil(formatTimeRequestTimestamp(context, until, now: now));

/// #2248: the phone was opened with the parent PIN: until when, that it locked again, or that this is not confirmed.
/// It changes by itself when the time passes. Shows nothing for a device without an opening.
class PinOpeningNotice extends ConsumerStatefulWidget {
  const PinOpeningNotice({super.key, required this.device, this.deviceName, this.padding = EdgeInsets.zero});

  final Device device;

  /// Set where the screen doesn't already name the device.
  final String? deviceName;
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<PinOpeningNotice> createState() => _PinOpeningNoticeState();
}

class _PinOpeningNoticeState extends ConsumerState<PinOpeningNotice> {
  Timer? _timer;

  void _updateAt(DateTime? change, DateTime now) {
    _timer?.cancel();
    _timer = change == null || !change.isAfter(now)
        ? null
        : Timer(change.difference(now), () {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final opening = widget.device.awaitingRestart ? null : widget.device.pinOpening;
    final now = ref.watch(clockProvider)();
    final state = pinOpeningState(opening, now);
    _updateAt(
      switch (state) {
        PinOpeningState.open => opening!.openUntil?.add(kPinReturnGrace),
        PinOpeningState.lockedAgain => opening!.lockedAgainAt!.add(kLockedAgainShownFor),
        _ => null,
      },
      now,
    );
    if (state == PinOpeningState.none) return const SizedBox.shrink();

    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final name = widget.deviceName?.trim() ?? '';
    final unconfirmed = state == PinOpeningState.unconfirmed;
    final color = unconfirmed ? tokens.onSurface : tokens.onPrimaryContainer;
    String clock(DateTime at) => formatTimeRequestTimestamp(context, at, now: now);
    return Padding(
      padding: widget.padding,
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Container(
          key: ValueKey('pinOpening-${widget.device.id}'),
          padding: const EdgeInsets.all(AppSpace.sm),
          decoration: BoxDecoration(
            color: unconfirmed ? tokens.severityWarning.withValues(alpha: 0.12) : tokens.primaryContainer,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: unconfirmed ? Border.all(color: tokens.warn) : null,
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  switch (state) {
                    PinOpeningState.lockedAgain => Icons.lock_outline,
                    PinOpeningState.open => Icons.lock_open_outlined,
                    _ => Icons.help_outline,
                  },
                  color: unconfirmed ? tokens.warn : color,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (name.isNotEmpty)
                      Text(firstStrongIsolate(name), style: text.labelLarge?.copyWith(color: color)),
                    Text(
                      switch (state) {
                        PinOpeningState.lockedAgain => l10n.pinLockedAgainAt(clock(opening!.lockedAgainAt!)),
                        PinOpeningState.open => pinOpenUntilText(context, opening!.openUntil, now: now),
                        _ => l10n.pinLockNotConfirmed(clock(opening!.openUntil!)),
                      },
                      style: (unconfirmed ? text.bodyMedium : text.titleMedium)?.copyWith(color: color),
                    ),
                    if (state == PinOpeningState.open)
                      Text(l10n.pinOpenedWithPin, style: text.bodySmall?.copyWith(color: color)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

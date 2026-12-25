import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/material.dart';

import '../api/models.dart';
import '../core/ltr_isolate.dart';
import '../l10n/l10n.dart';
import '../theme/app_tokens.dart';

/// The help for OSRA Kids Full, which is installed outside the Play Store and needs "Install anyway". Off
/// unless a test build that goes with Full sets `--dart-define=OSRA_FULL_CHILD_HELP=true`: a Parent app from a
/// store must not send parents past Google's warning, and OSRA Kids from Google Play never needs it.
/// `android/app/build.gradle.kts` and `ios/build-with-maps.sh` refuse the switch in a store build.
const bool kFullChildHelp = bool.fromEnvironment('OSRA_FULL_CHILD_HELP');

@visibleForTesting
bool debugFullChildHelp = false;

/// Every place that shows a [PlayProtectUpdateCard] asks this first. In a release build without the switch it
/// is a constant `false`, so the card and its texts are left out of the app.
@pragma('vm:prefer-inline')
bool get showsFullChildHelp => kFullChildHelp || (kDebugMode && debugFullChildHelp);

/// #1646: Play Protect walkthrough card with a 3-step animation
/// (Play Protect scan -> "Install anyway" -> done).
///
/// Used in two places:
/// - [PlayProtectUpdateCard.pairing]: on pairing/setup screens so parents know what to expect.
/// - [PlayProtectUpdateCard.updateWaiting]: on the child's device card / Phone setup when a Child
///   Full update is waiting for one tap on the child's phone, showing installed vs ready builds.
///
/// Uses a cancellable periodic timer driving implicit animations (`AnimatedContainer`,
/// `AnimatedSwitcher`) so reduced-motion (`MediaQuery.disableAnimationsOf`) stays static and
/// widget tests calling `pumpAndSettle()` settle cleanly without timing out.
class PlayProtectUpdateCard extends StatefulWidget {
  final String? childName;
  final PendingUpdate? pendingUpdate;
  final bool pairingMode;

  const PlayProtectUpdateCard.pairing({
    super.key,
    this.childName,
  })  : pendingUpdate = null,
        pairingMode = true;

  const PlayProtectUpdateCard.updateWaiting({
    super.key,
    required this.childName,
    required PendingUpdate this.pendingUpdate,
  }) : pairingMode = false;

  @override
  State<PlayProtectUpdateCard> createState() => _PlayProtectUpdateCardState();
}

class _PlayProtectUpdateCardState extends State<PlayProtectUpdateCard> {
  static const _stepInterval = Duration(milliseconds: 1800);
  Timer? _timer;
  int _activeStep = 1; // Default to "Install anyway" highlight when reduced-motion is on.
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      _timer?.cancel();
      _timer = null;
      _activeStep = 1;
      _initialized = true;
      return;
    }
    if (!_initialized) {
      _initialized = true;
      _activeStep = 0;
    }
    _timer ??= Timer.periodic(_stepInterval, (_) {
      if (!mounted) return;
      setState(() => _activeStep = (_activeStep + 1) % 3);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final rawName = widget.childName?.trim() ?? '';
    final safeChild = firstStrongIsolate(
      rawName.isNotEmpty ? rawName : l10n.childFallback,
    );
    final pending = widget.pendingUpdate;

    final title = widget.pairingMode
        ? l10n.playProtectPairingCardTitle
        : l10n.playProtectUpdateWaitingTitle(safeChild);
    final body = widget.pairingMode
        ? l10n.playProtectPairingCardBody
        : l10n.playProtectUpdateGuideBody;

    return Card(
      key: ValueKey(
        widget.pairingMode ? 'playProtectPairingCard' : 'playProtectUpdateWaitingCard',
      ),
      margin: EdgeInsets.zero,
      color: tokens.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: widget.pairingMode ? tokens.border : tokens.warn,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  widget.pairingMode
                      ? Icons.verified_user_outlined
                      : Icons.system_update_alt_outlined,
                  color: widget.pairingMode ? tokens.primary : tokens.warn,
                  size: 22,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    title,
                    style: textTheme.titleSmall?.copyWith(
                      color: tokens.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              body,
              style: textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
            ),
            if (pending != null) ...[
              const SizedBox(height: AppSpace.sm),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  _VersionPill(
                    key: const ValueKey('playProtectCurrentVersion'),
                    label: l10n.playProtectCurrentVersion(
                      ltrIsolate('${pending.currentBuild}'),
                    ),
                    background: tokens.surface,
                    foreground: tokens.onSurfaceVariant,
                    border: tokens.border,
                  ),
                  _VersionPill(
                    key: const ValueKey('playProtectReadyVersion'),
                    label: l10n.playProtectReadyVersion(
                      ltrIsolate('${pending.readyBuild}'),
                    ),
                    background: tokens.primaryContainer,
                    foreground: tokens.onPrimaryContainer,
                    border: tokens.primary,
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppSpace.md),
            _AnimatedWalkthroughStage(activeStep: _activeStep),
            const SizedBox(height: AppSpace.sm),
            _StepLine(
              number: '1',
              label: l10n.playProtectStepScan,
              active: _activeStep == 0,
              completed: _activeStep > 0,
            ),
            const SizedBox(height: AppSpace.xs),
            _StepLine(
              number: '2',
              label: l10n.playProtectStepInstallAnyway,
              active: _activeStep == 1,
              completed: _activeStep > 1,
            ),
            const SizedBox(height: AppSpace.xs),
            _StepLine(
              number: '3',
              label: l10n.playProtectStepDone,
              active: _activeStep == 2,
              completed: false,
            ),
          ],
        ),
      ),
    );
  }
}

class _AnimatedWalkthroughStage extends StatelessWidget {
  final int activeStep;
  const _AnimatedWalkthroughStage({required this.activeStep});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;

    final Color bgColor;
    final Color badgeColor;
    final IconData icon;
    final String label;
    switch (activeStep) {
      case 0:
        bgColor = tokens.warn.withValues(alpha: 0.12);
        badgeColor = tokens.warn;
        icon = Icons.security_outlined;
        label = l10n.playProtectAnimScan;
      case 1:
        bgColor = tokens.primary.withValues(alpha: 0.12);
        badgeColor = tokens.primary;
        icon = Icons.touch_app_outlined;
        label = l10n.playProtectAnimInstallAnyway;
      default:
        bgColor = tokens.ok.withValues(alpha: 0.14);
        badgeColor = tokens.ok;
        icon = Icons.check_circle_outline;
        label = l10n.playProtectAnimDone;
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.md,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: Column(
          key: ValueKey(activeStep),
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: badgeColor,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: tokens.onPrimary, size: 22),
            ),
            const SizedBox(height: AppSpace.xs),
            if (activeStep == 1)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.md,
                  vertical: AppSpace.xs,
                ),
                decoration: BoxDecoration(
                  color: tokens.primary,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: textTheme.labelMedium?.copyWith(
                    color: tokens.onPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              Text(
                label,
                textAlign: TextAlign.center,
                style: textTheme.labelLarge?.copyWith(
                  color: tokens.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StepLine extends StatelessWidget {
  final String number;
  final String label;
  final bool active;
  final bool completed;

  const _StepLine({
    required this.number,
    required this.label,
    required this.active,
    required this.completed,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final circleBg = completed
        ? tokens.ok
        : active
            ? tokens.primary
            : tokens.border;
    final circleFg = (active || completed) ? tokens.onPrimary : tokens.onSurface;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: circleBg, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: completed
              ? Icon(Icons.check, size: 14, color: circleFg)
              : Text(
                  ltrIsolate(number),
                  style: textTheme.labelSmall?.copyWith(
                    color: circleFg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            label,
            style: textTheme.bodySmall?.copyWith(
              color: (active || completed) ? tokens.onSurface : tokens.onSurfaceVariant,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

class _VersionPill extends StatelessWidget {
  final String label;
  final Color background;
  final Color foreground;
  final Color border;

  const _VersionPill({
    super.key,
    required this.label,
    required this.background,
    required this.foreground,
    required this.border,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

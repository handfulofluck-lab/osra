import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #1305 item 7 (ADR-0053): renders up to 3 surrounding messages before and 3 after
/// a flagged message inside the encrypted Social concerns vault.
///
/// Chat-style directional bubbles (sent at end in `primaryContainer`, received at start
/// in `surfaceVariant` with a 1 dp `outlineVariant` border, max 85% row width) keep
/// known speaker direction visually distinct across light/dark themes, 320 px / 200% scale,
/// and Arabic RTL. Unknown direction has no Received/Sent label and uses neutral,
/// non-outbound presentation.
class SocialContextThread extends StatelessWidget {
  final String flaggedText;
  final String severity;
  final String? flaggedDirection;
  final List<SocialContextLine> before;
  final List<SocialContextLine> after;
  final bool selectable;

  const SocialContextThread({
    super.key,
    required this.flaggedText,
    required this.severity,
    this.flaggedDirection,
    this.before = const [],
    this.after = const [],
    this.selectable = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.tokens;
    final l10n = context.l10n;
    final sevDot = tokens.severityDot(severity);
    final sevText = tokens.severityText(severity);

    final isFlaggedOutbound = flaggedDirection == 'outbound';
    final isFlaggedInbound = flaggedDirection == 'inbound';
    final flaggedHeading = isFlaggedOutbound
        ? '${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionOutbound}'
        : isFlaggedInbound
            ? '${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionInbound}'
            : l10n.socialContextFlaggedLabel;
    final flaggedBaseColor =
        isFlaggedOutbound ? scheme.primaryContainer : tokens.surfaceVariant;
    final flaggedBodyColor =
        isFlaggedOutbound ? scheme.onPrimaryContainer : tokens.onSurface;

    return LayoutBuilder(
      builder: (context, constraints) {
        final hasFiniteWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
        final maxBubbleWidth =
            hasFiniteWidth ? constraints.maxWidth * 0.85 : double.infinity;

        return Column(
          key: const ValueKey('socialContextThread'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (before.isNotEmpty) ...[
              Text(
                l10n.socialContextBeforeLabel,
                key: const ValueKey('socialContextBeforeHeader'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: tokens.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              for (var i = 0; i < before.length; i++) ...[
                _ContextBubble(
                  key: ValueKey('socialContextBefore-$i'),
                  line: before[i],
                  maxWidth: maxBubbleWidth,
                  selectable: selectable,
                ),
                if (i < before.length - 1) const SizedBox(height: AppSpace.xs),
              ],
              const SizedBox(height: AppSpace.sm),
            ],
            Align(
              key: const ValueKey('socialContextFlaggedAlign'),
              alignment: isFlaggedOutbound
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                child: Container(
                  key: const ValueKey('socialContextFlagged'),
                  padding: const EdgeInsets.all(AppSpace.md),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      sevDot.withValues(alpha: 0.14),
                      flaggedBaseColor,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: sevDot.withValues(alpha: 0.6),
                      width: 1.5,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        flaggedHeading,
                        key: const ValueKey('socialContextFlaggedHeader'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: sevText,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      selectable
                          ? SelectableText(
                              flaggedText,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: flaggedBodyColor,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          : Text(
                              flaggedText,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: flaggedBodyColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ],
                  ),
                ),
              ),
            ),
            if (after.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                l10n.socialContextAfterLabel,
                key: const ValueKey('socialContextAfterHeader'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: tokens.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              for (var i = 0; i < after.length; i++) ...[
                _ContextBubble(
                  key: ValueKey('socialContextAfter-$i'),
                  line: after[i],
                  maxWidth: maxBubbleWidth,
                  selectable: selectable,
                ),
                if (i < after.length - 1) const SizedBox(height: AppSpace.xs),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _ContextBubble extends StatelessWidget {
  final SocialContextLine line;
  final double maxWidth;
  final bool selectable;

  const _ContextBubble({
    super.key,
    required this.line,
    required this.maxWidth,
    required this.selectable,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.tokens;
    final l10n = context.l10n;
    final isOutbound = line.isOutbound;
    final isUnknown = line.direction == 'unknown';
    final directionLabel = isOutbound
        ? l10n.socialContextDirectionOutbound
        : isUnknown
            ? null
            : l10n.socialContextDirectionInbound;

    return Align(
      alignment: isOutbound
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.md,
            vertical: AppSpace.sm,
          ),
          decoration: BoxDecoration(
            color: isOutbound ? scheme.primaryContainer : tokens.surfaceVariant,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: isOutbound
                ? null
                : Border.all(color: scheme.outlineVariant, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (directionLabel != null) ...[
                Text(
                  directionLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isOutbound
                        ? scheme.onPrimaryContainer.withValues(alpha: 0.85)
                        : tokens.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
              ],
              selectable
                  ? SelectableText(
                      line.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isOutbound
                            ? scheme.onPrimaryContainer
                            : tokens.onSurface,
                      ),
                    )
                  : Text(
                      line.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isOutbound
                            ? scheme.onPrimaryContainer
                            : tokens.onSurface,
                      ),
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

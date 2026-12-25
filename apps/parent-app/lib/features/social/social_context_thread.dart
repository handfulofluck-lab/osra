import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../alerts/seen_lines.dart';

/// #1305 item 7 (ADR-0053): renders up to 3 surrounding messages before and 3 after
/// a flagged message inside the encrypted Social concerns vault.
///
/// Chat-style directional bubbles (sent at end in `primaryContainer`, received at start
/// in `surfaceVariant` with a 1 dp `outlineVariant` border, max 85% row width) keep
/// known speaker direction visually distinct across light/dark themes, 320 px / 200% scale,
/// and Arabic RTL. #1735: a line whose sender is not known sits on neither side: it takes the
/// full row width, in the neutral surface, and says "Sender not confirmed".
class SocialContextThread extends StatelessWidget {
  /// ADR-0088: set where the parent's app reports which flagged lines were on the screen. Only the flagged text is
  /// watched, never the messages around it.
  final String? flaggedEventId;
  final String flaggedText;
  final String severity;
  final String? flaggedDirection;
  final List<SocialContextLine> before;
  final List<SocialContextLine> after;
  final bool selectable;

  /// #1798: true for video/watch/browse content alerts (e.g. YouTube) so the box
  /// header says "Flagged content" instead of "Flagged message · Sender not confirmed".
  final bool isContent;

  const SocialContextThread({
    super.key,
    this.flaggedEventId,
    required this.flaggedText,
    required this.severity,
    this.flaggedDirection,
    this.before = const [],
    this.after = const [],
    this.selectable = false,
    this.isContent = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.tokens;
    final l10n = context.l10n;
    final sevDot = tokens.severityDot(severity);
    final sevText = tokens.severityText(severity);

    final isFlaggedOutbound = !isContent && flaggedDirection == 'outbound';
    final isFlaggedInbound = !isContent && flaggedDirection == 'inbound';
    final flaggedHeading = isContent
        ? l10n.socialContextFlaggedContentLabel
        : isFlaggedOutbound
            ? '${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionOutbound}'
            : isFlaggedInbound
                ? '${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionInbound}'
                : '${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionUnknown}';
    final isFlaggedUnknown = !isFlaggedOutbound && !isFlaggedInbound;
    final flaggedBaseColor =
        isFlaggedOutbound ? scheme.primaryContainer : tokens.surfaceVariant;
    final flaggedBodyColor =
        isFlaggedOutbound ? scheme.onPrimaryContainer : tokens.onSurface;

    final flaggedTextWidget = Text(
      flaggedText,
      style: theme.textTheme.bodyLarge?.copyWith(
        color: flaggedBodyColor,
        fontWeight: FontWeight.w600,
      ),
    );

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
                  fullWidth: hasFiniteWidth ? constraints.maxWidth : double.infinity,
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
                  : isFlaggedUnknown
                      ? AlignmentDirectional.center
                      : AlignmentDirectional.centerStart,
              child: ConstrainedBox(
                // #1735: not known is on neither side, so it fills the row.
                constraints: isFlaggedUnknown
                    ? BoxConstraints(
                        minWidth: hasFiniteWidth ? constraints.maxWidth : 0,
                        maxWidth: hasFiniteWidth ? constraints.maxWidth : double.infinity,
                      )
                    : BoxConstraints(maxWidth: maxBubbleWidth),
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
                          : _watched(context, flaggedTextWidget),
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
                  fullWidth: hasFiniteWidth ? constraints.maxWidth : double.infinity,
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

  Widget _watched(BuildContext context, Text text) {
    final id = flaggedEventId;
    if (id == null) return text;
    // Twice the letter size is more than a row of any of the app's seven languages needs.
    final rowHeight = MediaQuery.textScalerOf(context).scale(text.style?.fontSize ?? 16) * 2;
    return SeenLine(eventId: id, rowHeight: rowHeight, child: text);
  }
}

class _ContextBubble extends StatelessWidget {
  final SocialContextLine line;
  final double maxWidth;
  final double fullWidth;
  final bool selectable;

  const _ContextBubble({
    super.key,
    required this.line,
    required this.maxWidth,
    required this.fullWidth,
    required this.selectable,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.tokens;
    final l10n = context.l10n;
    final isOutbound = line.isOutbound;
    final isUnknown = !isOutbound && line.direction != 'inbound';
    final directionLabel = isOutbound
        ? l10n.socialContextDirectionOutbound
        : isUnknown
            ? l10n.socialContextDirectionUnknown
            : l10n.socialContextDirectionInbound;

    return Align(
      alignment: isOutbound
          ? AlignmentDirectional.centerEnd
          : isUnknown
              ? AlignmentDirectional.center
              : AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        // #1735: a line whose sender is not known is on neither side, so it fills the row.
        constraints: isUnknown
            ? BoxConstraints(
                minWidth: fullWidth.isFinite ? fullWidth : 0,
                maxWidth: fullWidth,
              )
            : BoxConstraints(maxWidth: maxWidth),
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
              ...[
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

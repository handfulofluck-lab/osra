import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #1305 item 7 (ADR-0051): renders up to 3 surrounding messages before and 3 after
/// a flagged message inside the encrypted Social concerns vault.
///
/// Designed as a single-column vertical flow with no fixed-width horizontal elements so
/// it remains readable and overflow-free at 320 px width, 200% text scale, light/dark
/// themes, and Arabic RTL.
class SocialContextThread extends StatelessWidget {
  final String flaggedText;
  final String severity;
  final List<SocialContextLine> before;
  final List<SocialContextLine> after;
  final bool selectable;

  const SocialContextThread({
    super.key,
    required this.flaggedText,
    required this.severity,
    this.before = const [],
    this.after = const [],
    this.selectable = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final sevDot = tokens.severityDot(severity);
    final sevText = tokens.severityText(severity);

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
              selectable: selectable,
            ),
            if (i < before.length - 1) const SizedBox(height: AppSpace.xs),
          ],
          const SizedBox(height: AppSpace.sm),
        ],
        Container(
          key: const ValueKey('socialContextFlagged'),
          padding: const EdgeInsets.all(AppSpace.md),
          decoration: BoxDecoration(
            color: sevDot.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: sevDot.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.socialContextFlaggedLabel,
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
                        color: tokens.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : Text(
                      flaggedText,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: tokens.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ],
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
              selectable: selectable,
            ),
            if (i < after.length - 1) const SizedBox(height: AppSpace.xs),
          ],
        ],
      ],
    );
  }
}

class _ContextBubble extends StatelessWidget {
  final SocialContextLine line;
  final bool selectable;

  const _ContextBubble({
    super.key,
    required this.line,
    required this.selectable,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final directionLabel = line.isOutbound
        ? l10n.socialContextDirectionOutbound
        : l10n.socialContextDirectionInbound;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.sm,
      ),
      decoration: BoxDecoration(
        color: line.isOutbound ? tokens.surfaceContainer : tokens.surfaceVariant,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            directionLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: tokens.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          selectable
              ? SelectableText(
                  line.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.onSurface,
                  ),
                )
              : Text(
                  line.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.onSurface,
                  ),
                ),
        ],
      ),
    );
  }
}

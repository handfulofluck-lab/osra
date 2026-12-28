import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #1372: shown instead of a pairing code when the server keeps this child closed. The parent did nothing wrong, so
/// the text is not red, and there is no retry, because a new code can never work here.
class ChildNotAvailableNotice extends StatelessWidget {
  final String text;

  /// Null leaves the screen the way the back arrow does.
  final VoidCallback? onBack;

  /// #2484: opens the family plan. Null where a plan would not help.
  final VoidCallback? onOpenPlan;

  const ChildNotAvailableNotice({super.key, required this.text, this.onBack, this.onOpenPlan});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(text, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: context.tokens.onSurface)),
        ),
        const SizedBox(height: AppSpace.md),
        if (onOpenPlan != null) ...[
          FilledButton(
            key: const ValueKey('pairOpenPlan'),
            onPressed: onOpenPlan,
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(context.l10n.planTitle, textAlign: TextAlign.center),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        OutlinedButton(
          key: const ValueKey('childNotAvailableBack'),
          onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          child: Text(MaterialLocalizations.of(context).backButtonTooltip),
        ),
      ],
    );
  }
}

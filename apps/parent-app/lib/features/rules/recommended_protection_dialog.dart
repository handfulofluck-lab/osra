import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../widgets/layout_helpers.dart';

/// Asks once before all [count] recommended categories are opened. True when the parent chose to turn them off.
///
/// Keeping the protection on is the default action, so it is the filled button and holds focus, as "Stay" does.
Future<bool> confirmTurnOffRecommended(BuildContext context, {required int count}) async {
  final l10n = context.l10n;
  final off = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: FittingDialogTitle(l10n.recommendedOffTitle),
      content: Text(l10n.recommendedOffBody(count)),
      actions: [
        TextButton(
          key: const ValueKey('recommended-turn-off'),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.recommendedOffAction),
        ),
        FilledButton(
          key: const ValueKey('recommended-keep-on'),
          autofocus: true,
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.recommendedOffKeep),
        ),
      ],
    ),
  );
  return off == true;
}

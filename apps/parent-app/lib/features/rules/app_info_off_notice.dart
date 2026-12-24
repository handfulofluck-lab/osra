import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #442: the phone says it doesn't send its app list and screen time, because nobody chose "Agree" there yet.
/// An empty list or "0 min" would read as "no apps" or "not used", so this stands in front of both.
class AppInfoOffNotice extends StatelessWidget {
  /// True above a list that was sent earlier: it can be out of date.
  final bool olderListShown;

  const AppInfoOffNotice({super.key, this.olderListShown = false});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('appInfoOff'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.appInfoOffTitle, style: theme.textTheme.titleSmall),
            const SizedBox(height: AppSpace.xs),
            Text(l10n.appInfoOffBody, style: theme.textTheme.bodyMedium),
            if (olderListShown) ...[
              const SizedBox(height: AppSpace.xs),
              Text(l10n.appInfoOffOlderList, style: theme.textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}

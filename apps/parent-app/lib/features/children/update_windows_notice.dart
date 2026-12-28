import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #2287: OSRA Kids on this computer can't install its update, because Windows is too old for it. The parent can
/// put that right on the computer; until then the running version keeps working.
class UpdateWindowsNotice extends StatelessWidget {
  const UpdateWindowsNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
        decoration: BoxDecoration(
          color: tokens.severityWarning.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: tokens.warn),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Icon(Icons.update, size: 20, color: tokens.warn)),
            const SizedBox(width: AppSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.updateWindowsFirstTitle, style: text.labelLarge),
                  Text(l10n.updateWindowsFirstBody, style: text.bodySmall?.copyWith(color: tokens.onSurface)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

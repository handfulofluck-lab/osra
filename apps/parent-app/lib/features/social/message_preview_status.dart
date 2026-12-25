import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// ADR-0090 (#1981): whether this phone checks incoming message previews, and if not, what to do on the child's
/// phone. The server makes the word; without one there is nothing to say and nothing is shown.
class MessagePreviewStatusLine extends StatelessWidget {
  final Device device;

  /// Set where the screen doesn't already name the phone.
  final String? deviceName;
  const MessagePreviewStatusLine({super.key, required this.device, this.deviceName});

  /// A phone whose protection is starting again has its own notice, which comes first.
  static bool appliesTo(Device device) => device.messagePreviews != null && !device.awaitingRestart;

  @override
  Widget build(BuildContext context) {
    if (!appliesTo(device)) return const SizedBox.shrink();
    final l10n = context.l10n;
    final tokens = context.tokens;
    final (icon, color, text) = switch (device.messagePreviews) {
      'running' => (Icons.check_circle_outline, tokens.ok, l10n.messagePreviewsRunning),
      'needs_agreement' => (Icons.priority_high, tokens.warn, l10n.messagePreviewsNeedsAgreement),
      'needs_access' => (Icons.priority_high, tokens.warn, l10n.messagePreviewsNeedsAccess),
      'not_available' => (Icons.block, tokens.onSurfaceVariant, l10n.messagePreviewsNotAvailable),
      // Also a word this version doesn't know: it must never read as "running".
      _ => (Icons.help_outline, tokens.warn, l10n.messagePreviewsNotConfirmed),
    };
    final name = deviceName?.trim() ?? '';
    final styles = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        key: ValueKey('messagePreviews-${device.id}'),
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Icon(icon, size: 20, color: color)),
            const SizedBox(width: AppSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (name.isNotEmpty) Text(firstStrongIsolate(name), style: styles.bodySmall),
                  Text(l10n.messagePreviewsTitle, style: styles.labelLarge),
                  Text(text, style: styles.bodySmall?.copyWith(color: tokens.onSurface)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

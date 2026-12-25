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

  /// This word is about the family's country, not about a phone, so it is said once and without a phone's name.
  static bool isAboutFamily(Device device) => device.messagePreviews == 'not_available';

  /// The lines for one child's phones, each named when there are several.
  static List<Widget> forDevices(List<Device> devices) {
    final shown = devices.where(appliesTo).toList();
    return [
      for (final d in shown.where((d) => !isAboutFamily(d)))
        MessagePreviewStatusLine(device: d, deviceName: devices.length > 1 ? d.effectiveName : null),
      if (shown.where(isAboutFamily).firstOrNull case final any?) MessagePreviewStatusLine(device: any),
    ];
  }

  /// What the chat checks of a phone can do, in the words of its capability report, or null for a phone without a
  /// word about previews. OSRA Kids from Google Play reads a message in two ways: on the screen, with Accessibility
  /// (which `app_blocking` stands for), and in the notification. Only both together are "ready".
  static String? chatCheckState(Device device) {
    if (device.messagePreviews == null) return null;
    // Without a known country, and in the United States, the server closes every chat check, not only previews.
    if (isAboutFamily(device)) return 'unavailable';
    final screen = device.setup?.feature('app_blocking') == 'ready';
    final previews = device.messagePreviews == 'running' && !device.awaitingRestart;
    if (screen && previews) return 'ready';
    return screen || previews ? 'degraded' : 'unavailable';
  }

  @override
  Widget build(BuildContext context) {
    if (!appliesTo(device)) return const SizedBox.shrink();
    final l10n = context.l10n;
    final tokens = context.tokens;
    final (icon, color, text) = switch (device.messagePreviews) {
      'running' => (Icons.check_circle_outline, tokens.ok, l10n.messagePreviewsRunning),
      'needs_notice' => (Icons.priority_high, tokens.warn, l10n.messagePreviewsNeedsNotice),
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

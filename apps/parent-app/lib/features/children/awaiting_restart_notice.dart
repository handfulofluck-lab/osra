import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #1372: protection started again on the server, but this device has not come back. It takes the place of
/// "Online", "Offline" or "protected", because none of them is known to be true.
class AwaitingRestartNotice extends StatelessWidget {
  final Device device;

  /// Set where the screen doesn't already name the device.
  final String? deviceName;
  const AwaitingRestartNotice({super.key, required this.device, this.deviceName});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final name = deviceName?.trim() ?? '';
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: Container(
        key: ValueKey('awaitingRestart-${device.id}'),
        padding: const EdgeInsetsDirectional.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
        decoration: BoxDecoration(
          color: tokens.severityWarning.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: tokens.warn),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Icon(Icons.gpp_maybe_outlined, size: 20, color: tokens.warn)),
            const SizedBox(width: AppSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (name.isNotEmpty) Text(firstStrongIsolate(name), style: text.labelLarge),
                  Text(
                    device.platform == 'ios' ? l10n.awaitingRestartIphone : l10n.awaitingRestartDevice,
                    style: text.bodySmall?.copyWith(color: tokens.onSurface),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

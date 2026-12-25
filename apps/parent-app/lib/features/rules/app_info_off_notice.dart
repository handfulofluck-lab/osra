import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// #442: the phone says it doesn't send its app list and screen time, because nobody chose "Agree" there yet.
/// An empty list or "0 min" would read as "no apps" or "not used", so this stands in front of both.
class AppInfoOffNotice extends StatelessWidget {
  /// True above a list that was sent earlier: it can be out of date.
  final bool olderListShown;

  /// The phones it is about, when the child has more than one device and the page doesn't already say which.
  final List<String> deviceNames;

  const AppInfoOffNotice({super.key, this.olderListShown = false, this.deviceNames = const []});

  /// The notice for a child's [devices], or null when every one of them sends its app list and screen time.
  static AppInfoOffNotice? forDevices(List<Device> devices, {bool olderListShown = false}) {
    final off = [for (final d in devices) if (d.appInfoOff) d];
    if (off.isEmpty) return null;
    return AppInfoOffNotice(
      olderListShown: olderListShown,
      deviceNames: devices.length > 1 ? [for (final d in off) d.effectiveName.trim()] : const [],
    );
  }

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
            for (final name in deviceNames)
              if (name.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.xs),
                  child: Text(isolateDeviceLabel(name), style: theme.textTheme.labelLarge),
                ),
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

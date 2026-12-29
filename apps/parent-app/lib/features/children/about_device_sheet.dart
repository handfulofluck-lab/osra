import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';

/// #1687 (ADR-0060): which OSRA app and build a child's device runs, behind the device card's
/// three-dots menu. Layout and wording: UI/UX Bureau ruling on #1687 (comment 7630200786).
Future<void> showAboutDeviceSheet(BuildContext context, Device device) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: AboutDeviceSheet(device: device),
    ),
  );
}

/// `0.2.0 (1788)` as phones show it; the version alone when the build is unknown; null when the
/// device has not reported a version.
String? aboutDeviceVersionText(Device device) {
  final version = device.clientVersion;
  if (version == null) return null;
  final build = device.clientBuild;
  return build == null ? version : '$version ($build)';
}

/// The app's name as the child sees it, or null when the device has not said which app it runs.
String? aboutDeviceAppName(AppLocalizations l10n, Device device) => switch (device.clientApp) {
      'child-android' || 'child-ios' => l10n.aboutDeviceAppKids,
      'agent-desktop' || 'agent-macos' => l10n.appName,
      _ => null,
    };

/// Android only: "Full" or "Store". Null hides the row (iPhone, Mac, Windows, or not reported).
String? aboutDeviceEdition(AppLocalizations l10n, Device device) {
  if (device.platform.trim().toLowerCase() != 'android') return null;
  return switch (device.clientFlavour) {
    'full' => l10n.aboutDeviceEditionFull,
    'play' => l10n.aboutDeviceEditionStore,
    _ => null,
  };
}

/// `Android 14`, `iOS 18.1`, `Windows 10 (10.0.19045)`: the system's own name and its version. Null when neither is known.
String? aboutDeviceSystem(Device device) {
  final platform = device.platform.trim();
  if (platform.toLowerCase() == 'windows') {
    final build = windowsBuildNumber(device.osVersion);
    return [windowsName(device.osVersion), if (build != null) '($build)'].join(' ');
  }
  final name = switch (platform.toLowerCase()) {
    'android' => 'Android',
    'ios' => 'iOS',
    'macos' => 'macOS',
    _ => platform,
  };
  final version = device.osVersion.trim();
  final text = [name, version].where((part) => part.isNotEmpty).join(' ');
  return text.isEmpty ? null : text;
}

class AboutDeviceSheet extends StatelessWidget {
  const AboutDeviceSheet({super.key, required this.device});

  final Device device;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = Theme.of(context).textTheme;
    final version = aboutDeviceVersionText(device);
    final appName = aboutDeviceAppName(l10n, device);
    final edition = aboutDeviceEdition(l10n, device);
    final system = aboutDeviceSystem(device);
    final changedAt = device.clientChangedAt;

    return SingleChildScrollView(
      key: ValueKey('aboutDeviceSheet-${device.id}'),
      padding: const EdgeInsetsDirectional.fromSTEB(
          AppSpace.xl, 0, AppSpace.xl, AppSpace.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              isolateDeviceLabel(device.effectiveName),
              key: const ValueKey('aboutDeviceTitle'),
              style: textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          if (version == null)
            Text(
              l10n.aboutDeviceNotReported,
              key: const ValueKey('aboutDeviceNotReported'),
              style: textTheme.bodyMedium,
            )
          else ...[
            if (appName != null)
              _Row(
                rowKey: 'aboutDeviceApp',
                label: l10n.aboutDeviceRowApp,
                value: appName,
              ),
            _Row(
              rowKey: 'aboutDeviceVersion',
              label: l10n.aboutDeviceRowVersion,
              value: ltrIsolate(version),
            ),
            if (edition != null)
              _Row(
                rowKey: 'aboutDeviceEdition',
                label: l10n.aboutDeviceRowEdition,
                value: edition,
              ),
            if (system != null)
              _Row(
                rowKey: 'aboutDeviceSystem',
                label: l10n.aboutDeviceRowSystem,
                value: ltrIsolate(system),
              ),
            if (changedAt != null) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                l10n.aboutDeviceAppUpdated(DateFormat.yMMMd(context.localeName)
                    .format(changedAt.toLocal())),
                key: const ValueKey('aboutDeviceUpdated'),
                style: textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.rowKey, required this.label, required this.value});

  final String rowKey;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: MergeSemantics(
        child: LabelValueRow(
          key: ValueKey(rowKey),
          label: label,
          value: value,
          labelStyle: textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant),
          valueStyle: textTheme.bodyLarge,
        ),
      ),
    );
  }
}

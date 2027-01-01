import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/layout_helpers.dart';
import '../children/phone_setup_section.dart';
import '../children/rename_device_sheet.dart' show formatDeviceCardSubtitle;

/// M4 (#1305, Batch B2): dedicated `Settings > Permissions` screen (`/settings/permissions`)
/// showing each paired child device's reported capability/permission status (green Ready / amber
/// Limited / red Unavailable chips and missing grants fix list) off the Overview device cards.
///
/// Shared by both Android and iOS Parent apps. Uses only existing Bureau-approved l10n strings.
class PermissionsScreen extends ConsumerWidget {
  const PermissionsScreen({super.key});

  String _statusLabel(AppLocalizations l10n, Device device) =>
      device.awaitingRestart
          ? ''
          : device.protectionRemovedWithParentPin
              ? l10n.statusProtectionRemovedByParentPin
              : (device.status == 'online'
                  ? l10n.statusOnline
                  : l10n.statusOffline);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final family = ref.watch(familyProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.familyPermissions)),
      body: SafeArea(
        child: family.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ErrorRetryView(
            message: friendlyErrorText(l10n, e, () => l10n.familyLoadFailed),
            onRetry: () => ref.invalidate(familyProvider),
          ),
          data: (overview) {
            final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
            final devices = overview.devices
                .map((d) => resolveDeviceDisplayName(d, renameOverrides))
                .toList();
            final childNames = <String, String>{
              for (final c in overview.children) c.id: c.displayName,
            };

            return RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(familyProvider);
                await ref.read(familyProvider.future);
              },
              child: devices.isEmpty
                  ? ListView(
                      key: const ValueKey('settingsPermissionsEmpty'),
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(AppSpace.lg),
                      children: [
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.devices_other),
                            title: Text(l10n.noDevicesRegistered),
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      key: const ValueKey('settingsPermissionsList'),
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(AppSpace.lg),
                      itemCount: devices.length,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
                      itemBuilder: (context, index) {
                        final device = devices[index];
                        final childName = childNames[device.childId];
                        final title = childName == null
                            ? firstStrongIsolate(device.effectiveName)
                            : '${firstStrongIsolate(childName)} · ${firstStrongIsolate(device.effectiveName)}';
                        final platformLabel = formatDevicePlatformLabel(device.platform, device.osVersion);
                        final subtitle = formatDeviceCardSubtitle(
                          device: device,
                          platformLabel: platformLabel,
                          statusLabel: _statusLabel(l10n, device),
                        );

                        return Card(
                          key: ValueKey('permissionsDeviceCard-${device.id}'),
                          margin: EdgeInsets.zero,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ListTile(
                                leading: Icon(switch (device.platform) {
                                  'android' => Icons.android,
                                  'ios' => Icons.apple,
                                  _ => Icons.devices_other,
                                }),
                                title: Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  subtitle,
                                  style: device.protectionRemovedWithParentPin
                                      ? TextStyle(color: context.tokens.warn)
                                      : null,
                                ),
                              ),
                              PhoneSetupSection(device: device, childName: childName),
                              const SizedBox(height: AppSpace.xs),
                            ],
                          ),
                        );
                      },
                    ),
            );
          },
        ),
      ),
    );
  }
}

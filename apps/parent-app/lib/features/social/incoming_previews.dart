import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';

/// ADR-0076 (#1981): the Parent switches for incoming message previews on phones with the Google Play edition of
/// OSRA Kids. Off in every build until the phone side ships, so no parent sees a switch that does nothing.
/// Turn on with `--dart-define=OSRA_INCOMING_PREVIEWS=true`, or override [incomingPreviewsVisibleProvider] in
/// tests. It does not follow `OSRA_UX_FINAL`: this is a feature gate, not a screen redesign.
const bool kEnableIncomingPreviews = bool.fromEnvironment('OSRA_INCOMING_PREVIEWS', defaultValue: false);

final incomingPreviewsVisibleProvider = Provider<bool>((ref) => kEnableIncomingPreviews);

/// The family switch as the server holds it (`GET /v1/family/incoming-previews`).
final familyPreviewsProvider = FutureProvider.autoDispose<FamilyPreviews>((ref) async {
  final res = await ref.watch(apiClientProvider).raw.get('/v1/family/incoming-previews');
  return FamilyPreviews.fromJson(Map<String, dynamic>.from(res.data as Map));
});

/// What a parent was looking at when they turned an app on. The save must still match both.
typedef PreviewVersions = ({int rules, int family});

/// Why the last change was not made.
enum PreviewNotice {
  /// The choice changed elsewhere. The current one is on screen and needs a new tap.
  changed,

  /// The choice changed elsewhere and the current one could not be loaded.
  changedUnconfirmed,
}

/// What the child's Play phones say about preview checking.
enum PreviewPhoneState { ready, missingPermission, needsUpdate, notConfirmed }

bool isPlayPhone(Device device) =>
    device.platform == 'android' &&
    (device.clientFlavour ?? device.capabilityFlavour) == 'play';

/// One phone's state. Anything old, absent or unknown is [PreviewPhoneState.notConfirmed], never ready.
PreviewPhoneState previewPhoneState(Device device) {
  final setup = device.setup;
  if (setup == null || setup.reportedAt == null || setup.stale) return PreviewPhoneState.notConfirmed;
  return switch (setup.feature('notification_scan')) {
    'ready' => PreviewPhoneState.ready,
    // The server gives this word to a Play build that has no preview checking at all.
    'not_supported' => PreviewPhoneState.needsUpdate,
    'unavailable' when setup.missing.contains('notification_listener') => PreviewPhoneState.missingPermission,
    _ => PreviewPhoneState.notConfirmed,
  };
}

/// The family switch, its explanation and the state of the phones. The per-app switches sit under each app row.
class IncomingPreviewsFamilyCard extends StatelessWidget {
  const IncomingPreviewsFamilyCard({
    super.key,
    required this.family,
    required this.isOwner,
    required this.busy,
    required this.notice,
    required this.phones,
    required this.onChanged,
    required this.onRetry,
  });

  final AsyncValue<FamilyPreviews> family;

  /// Null while the family has not loaded. Then the switch stays locked, and nobody is told they are not the owner.
  final bool? isOwner;
  final bool busy;
  final PreviewNotice? notice;
  final List<Device> phones;
  final void Function(bool enabled, FamilyPreviews seen) onChanged;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant);
    if (family.hasError && !family.isLoading && notice != PreviewNotice.changedUnconfirmed) {
      return ErrorRetryView(
        key: const ValueKey('previewsLoadError'),
        message: l10n.rulesLoadFailed,
        onRetry: onRetry,
      );
    }
    // A value kept from before a failed or running refresh is not the current choice.
    final current = family.isLoading || family.hasError ? null : family.valueOrNull;
    final shown = family.valueOrNull;
    final states = phones.map(previewPhoneState).toSet();
    // Until the choice is loaded, or loaded again after a conflict, a switch in either position would be a guess.
    final known = shown != null && notice != PreviewNotice.changedUnconfirmed;
    final title = Text(l10n.socialPreviewsFamilyTitle);
    final description = Text(l10n.socialPreviewsFamilyDesc, style: small);
    Widget note(String key, String text) => Padding(
          key: ValueKey(key),
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Text(text, style: small),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (known)
          SwitchListTile.adaptive(
            key: const ValueKey('previewsFamilySwitch'),
            contentPadding: EdgeInsets.zero,
            title: title,
            subtitle: description,
            value: shown.enabled,
            onChanged: busy || isOwner != true || current == null ? null : (v) => onChanged(v, current),
          )
        else
          ListTile(contentPadding: EdgeInsets.zero, title: title, subtitle: description),
        // The limits are read before the switch is turned on, not after.
        note('previewsLimits', l10n.socialPreviewActiveNote),
        // Only for the person about to decide. The apps may be another child's, which this page does not show.
        if (known && !shown.enabled && isOwner == true)
          note('previewsEarlierChoices', l10n.socialPreviewsEarlierChoicesNote),
        if (isOwner == false) note('previewsOwnerOnly', l10n.socialPreviewsOwnerOnlyNote),
        if (notice == PreviewNotice.changed)
          Semantics(liveRegion: true, child: note('previewsChanged', l10n.socialPreviewsMasterConflict)),
        if (notice == PreviewNotice.changedUnconfirmed) ...[
          Semantics(liveRegion: true, child: note('previewsChangedUnconfirmed', l10n.socialPreviewsConflictUnconfirmed)),
          TextButton(
            key: const ValueKey('previewsRetry'),
            onPressed: busy ? null : onRetry,
            child: Text(l10n.retry),
          ),
        ],
        if (current?.enabled == true) ...[
          if (states.contains(PreviewPhoneState.missingPermission))
            note('previewsMissingPermission', l10n.socialPreviewMissingPermission),
          if (states.contains(PreviewPhoneState.needsUpdate)) note('previewsNeedsUpdate', l10n.socialPreviewNeedsStoreUpdate),
          if (states.contains(PreviewPhoneState.notConfirmed)) note('previewsNotConfirmed', l10n.socialMixedPhonesNotConfirmed),
        ],
        const Divider(height: AppSpace.lg),
      ],
    );
  }
}

/// The preview switch under one app row.
class IncomingPreviewAppSwitch extends StatelessWidget {
  const IncomingPreviewAppSwitch({super.key, required this.appKey, required this.appLabel, required this.value, required this.onChanged});

  final String appKey;
  final String appLabel;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: AppSpace.xl),
      child: SwitchListTile.adaptive(
        key: ValueKey('previewAppSwitch-$appKey'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        // Fourteen switches share one label, so a screen reader hears the app's name first.
        title: Text(l10n.socialAppPreviewLabel, semanticsLabel: '$appLabel. ${l10n.socialAppPreviewLabel}'),
        subtitle: appKey == 'whatsapp' ? Text(l10n.socialPreviewWhatsappNote) : null,
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

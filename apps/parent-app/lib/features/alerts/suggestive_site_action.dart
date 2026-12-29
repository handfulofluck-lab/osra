import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';

const suggestiveSiteCategory = 'suggestive_site';

/// Set by the server when the alert has a site name and this parent's access doesn't include it.
const siteNameWithheldKey = 'siteNameWithheld';

final _siteHost = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]{1,59})$',
);

String? suggestiveSiteDomain(Alert alert) {
  if (alert.category != suggestiveSiteCategory) return null;
  final raw = alert.metadata['domain'];
  if (raw is! String) return null;
  final domain = raw.trim().toLowerCase();
  return domain.length <= 253 && _siteHost.hasMatch(domain) ? domain : null;
}

String _childName(Alert alert, String? familyName, AppLocalizations l10n) {
  final params = alert.metadata['bodyParams'];
  final name = params is Map ? params['childName'] : null;
  final current = familyName?.trim() ?? '';
  if (current.isNotEmpty) return current;
  return name is String && name.trim().isNotEmpty
      ? name.trim()
      : l10n.childFallback;
}

String formatSuggestiveSiteBody(
  Alert alert,
  AppLocalizations l10n, {
  String? childName,
}) {
  final domain = suggestiveSiteDomain(alert);
  final child = firstStrongIsolate(_childName(alert, childName, l10n));
  if (domain != null) return l10n.alertBodySuggestiveSite(child, ltrIsolate(domain));
  return alert.metadata[siteNameWithheldKey] == true
      ? l10n.alertBodySuggestiveSiteNoName(child)
      : '';
}

bool _ruleCoversSite(String rule, String domain) {
  final host = rule
      .trim()
      .toLowerCase()
      .replaceFirst(RegExp(r'^\*\.'), '')
      .replaceFirst(RegExp(r'\.+$'), '');
  return host.isNotEmpty && (host == domain || domain.endsWith('.$host'));
}

class SuggestiveSiteAction extends ConsumerStatefulWidget {
  const SuggestiveSiteAction({super.key, required this.alert});

  final Alert alert;

  @override
  ConsumerState<SuggestiveSiteAction> createState() =>
      _SuggestiveSiteActionState();
}

class _SuggestiveSiteActionState extends ConsumerState<SuggestiveSiteAction> {
  bool _saving = false;
  bool _failed = false;

  Future<void> _blockSite() async {
    if (_saving) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final alert = widget.alert;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final response = await container.read(apiClientProvider).raw.post(
            '/v1/alerts/${Uri.encodeComponent(alert.id)}/block-site',
          );
      final payload = response.data;
      if (payload is! Map || payload['blocked'] != true) {
        if (mounted) setState(() => _failed = true);
        return;
      }
      container.invalidate(rulesProvider(alert.childId));
      final devices = container
              .read(familyProvider)
              .valueOrNull
              ?.devicesFor(alert.childId) ??
          const <Device>[];
      for (final device in devices) {
        container.invalidate(deviceCommandHistoryProvider(device.id));
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final domain = suggestiveSiteDomain(alert);
    if (domain == null || alert.childId.isEmpty) return const SizedBox.shrink();

    final overview = ref.watch(familyProvider).valueOrNull;
    final parent = overview?.parent;
    if (parent == null ||
        (parent.role != 'owner' &&
            !parent.permissions.toSet().containsAll(['alerts', 'rules']))) {
      return const SizedBox.shrink();
    }

    final rules = ref.watch(rulesProvider(alert.childId));
    final web = rules.valueOrNull?.webFilter;
    // Read the current rule list rather than latching a receipt on the alert.
    // Removing the rule in Web filter makes the action available again.
    final blocked = !rules.isLoading &&
        web != null &&
        !web.allowedDomains.any((rule) => _ruleCoversSite(rule, domain)) &&
        web.blockedDomains.any((rule) => _ruleCoversSite(rule, domain));
    final childName = overview?.children
        .where((child) => child.id == alert.childId)
        .firstOrNull
        ?.displayName;
    final l10n = context.l10n;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FilledButton(
          key: ValueKey('suggestive-site-block-${alert.id}'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _saving || rules.isLoading || blocked ? null : _blockSite,
          child: Text(blocked ? l10n.blocked : l10n.alertActionBlockSite),
        ),
        if (blocked)
          Semantics(
            liveRegion: true,
            child: Text(
              l10n.alertActionBlockSiteDone(
                firstStrongIsolate(_childName(alert, childName, l10n)),
              ),
            ),
          )
        else if (_failed)
          Semantics(
            liveRegion: true,
            child: Text(
              l10n.alertActionBlockSiteFailed,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
            ),
          ),
      ],
    );
  }
}

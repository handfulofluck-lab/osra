import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../social/social_app_catalog.dart' show socialMonitoringSelectionVersion;
import 'alert_detail_screen.dart' show alertAppLabel;

/// The two alerts about an app that is already on the child's phone: it was installed, or opened for the first
/// time. Neither is a request (#2544): the phone holds nothing back, so there is nothing to allow.
bool isNewAppAlert(Alert alert) =>
    alert.category == 'install_request' || alert.category == 'app_first_used';

String _packageId(Alert alert) => alert.metadata['packageId']?.toString().trim() ?? '';

bool _isBlocked(RuleSet rules, String packageId) =>
    rules.appRules.any((rule) => rule.packageId == packageId && rule.action == 'block');

/// "Block this app", or the line that says it is blocked.
///
/// The line comes from the child's rules as they are now, so an app the parent blocked anywhere else reads as
/// blocked here, and one that was unblocked can be blocked again.
class NewAppActions extends ConsumerStatefulWidget {
  const NewAppActions({super.key, required this.alert});

  final Alert alert;

  @override
  ConsumerState<NewAppActions> createState() => _NewAppActionsState();
}

class _NewAppActionsState extends ConsumerState<NewAppActions> with ChildVisitGuard {
  bool _saving = false;

  Future<void> _block() async {
    if (_saving) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final l10n = context.l10n;
    final alert = widget.alert;
    final packageId = _packageId(alert);
    final name = alertAppLabel(alert);
    final visit = visitFor(alert.childId);
    final refreshSavedRules = savedRulesRefresher(visit);
    final unsaved = UnsavedChildNotice.of(context, childId: alert.childId, page: 'rules');
    setState(() => _saving = true);
    try {
      final api = container.read(apiClientProvider).raw;
      for (var attempt = 0;; attempt++) {
        final res = await api.get('/v1/rules/${alert.childId}');
        final rules = RuleSet.fromJson(Map<String, dynamic>.from(res.data as Map));
        if (_isBlocked(rules, packageId)) break;
        // The parent left, or signed out: nothing more is sent, and the notice names the child.
        if (!isCurrentVisit(visit)) return unsaved.show();
        // The server replaces the whole list, so the save names the version of the rules the list was built on.
        final version = socialMonitoringSelectionVersion(rules);
        if (version == null) throw StateError('rules without a version');
        try {
          // Only appRules are sent (#1856): a change another parent made to the other rules stays.
          await api.patch('/v1/rules/${alert.childId}', data: {
            'appRules': [
              // One rule for each app: the block takes the place of a time limit.
              for (final rule in rules.appRules)
                if (rule.packageId != packageId) rule.toJson(),
              {'packageId': packageId, 'appName': name.isEmpty ? packageId : name, 'action': 'block'},
            ],
            'expectedRulesVersion': version,
          });
          break;
        } on DioException catch (e) {
          // The rules changed in between: the block still holds on the newest list, so it is tried once more.
          if (e.response?.statusCode != 409 || attempt > 0 || !isCurrentVisit(visit)) rethrow;
        }
      }
      refreshSavedRules();
    } catch (e) {
      if (!isCurrentVisit(visit)) return unsaved.show();
      showErrorSnackBar(context, friendlyErrorText(l10n, e, () => l10n.blockFailed));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final packageId = _packageId(alert);
    final parent = ref.watch(familyProvider).valueOrNull?.parent;
    final mayChangeRules = parent != null && (parent.role == 'owner' || parent.permissions.contains('rules'));
    if (packageId.isEmpty || alert.childId.isEmpty || !mayChangeRules) return const SizedBox.shrink();

    final l10n = context.l10n;
    final rules = ref.watch(rulesProvider(alert.childId));
    final saved = rules.valueOrNull;
    final blocked = saved != null && _isBlocked(saved, packageId);
    if (blocked) {
      final name = alertAppLabel(alert);
      return Semantics(
        liveRegion: true,
        child: Row(
          key: const ValueKey('newAppBlocked'),
          children: [
            Icon(Icons.block, size: 20, color: context.tokens.onSurfaceVariant),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                name.isEmpty ? l10n.appBlockedSnack : l10n.appBlockedNamedSnack(firstStrongIsolate(name)),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ],
        ),
      );
    }
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        key: const ValueKey('newAppBlock'),
        onPressed: _saving || rules.isLoading ? null : _block,
        child: Text(l10n.blockThisApp, textAlign: TextAlign.center),
      ),
    );
  }
}

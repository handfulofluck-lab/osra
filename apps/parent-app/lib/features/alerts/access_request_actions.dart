import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../providers/rules_save.dart';
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/unsaved_child_notice.dart';
import 'app_alert_presentation.dart';

typedef AccessRequestResolved = void Function(String resolution, DateTime at);

enum _AccessAction { allow, keepBlocked }

class AccessRequestActions extends ConsumerStatefulWidget {
  final Alert alert;
  final AppAlertIdentity identity;
  final AccessRequestResolved? onResolved;
  final DateTime Function()? nowProvider;

  const AccessRequestActions({
    super.key,
    required this.alert,
    required this.identity,
    this.onResolved,
    this.nowProvider,
  });

  @override
  ConsumerState<AccessRequestActions> createState() =>
      _AccessRequestActionsState();
}

class _AccessRequestActionsState extends ConsumerState<AccessRequestActions>
    with ChildVisitGuard {
  bool _saving = false;
  bool _failed = false;

  /// The other parent gave this app a different rule at the same time.
  bool _conflict = false;
  _AccessAction? _pendingAction;
  _AccessAction? _failedAction;
  String? _resolution;
  String? _resolvedByName;
  DateTime? _resolvedAt;

  @override
  void initState() {
    super.initState();
    _syncResolution();
  }

  @override
  void didUpdateWidget(AccessRequestActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.alert.id != widget.alert.id ||
        oldWidget.alert.acknowledged != widget.alert.acknowledged ||
        oldWidget.alert.metadata['resolution'] !=
            widget.alert.metadata['resolution'] ||
        oldWidget.alert.metadata['resolvedByName'] !=
            widget.alert.metadata['resolvedByName'] ||
        oldWidget.alert.metadata['resolvedAt'] !=
            widget.alert.metadata['resolvedAt']) {
      final keepLocalOutcome = oldWidget.alert.id == widget.alert.id &&
          _resolution != null &&
          widget.alert.metadata['resolution'] == null;
      if (!keepLocalOutcome) _syncResolution();
    }
  }

  void _syncResolution() {
    final metadata = widget.alert.metadata;
    final receipt = widget.alert.accessRequestResolution;
    final resolution = receipt?.action ?? metadata['resolution']?.toString();
    _resolution = resolution == 'allowed' || resolution == 'kept_blocked'
        ? resolution
        : null;
    _resolvedByName =
        receipt?.actorName ?? metadata['resolvedByName']?.toString();
    _resolvedAt = receipt?.resolvedAt ??
        DateTime.tryParse(metadata['resolvedAt']?.toString() ?? '');
  }

  Future<void> _allow() => _resolveWithRule(_AccessAction.allow);

  Future<void> _keepBlocked() => _resolveWithRule(_AccessAction.keepBlocked);

  Future<void> _resolveWithRule(_AccessAction action) async {
    if (_saving) return;
    // #1532: PATCH /v1/rules reconciles pending access requests and publishes a
    // WebSocket alert frame before returning, which can unmount this widget while
    // the request is still in flight. Capture the ProviderContainer and IDs up
    // front so rulesProvider(childId) and related caches always invalidate even if
    // this State is disposed mid-await.
    final container = ProviderScope.containerOf(context, listen: false);
    final childId = widget.alert.childId;
    final alertId = widget.alert.id;
    final name = widget.identity.name;
    final visit = visitFor(childId);
    final unsaved =
        UnsavedChildNotice.of(context, childId: childId, page: 'rules');
    final stillSignedIn = sameSignIn(visit);
    var ruleSaved = false;
    setState(() {
      _saving = true;
      _failed = false;
      _pendingAction = action;
    });
    try {
      final api = container.read(apiClientProvider).raw;
      final packageId = appAlertPackageId(widget.alert);
      if (packageId.isEmpty)
        throw StateError('app_blocked alert has no packageId');
      await saveRulesChange(
        api,
        childId,
        change: (rules) => withAppRule(
          rules,
          packageId,
          AppRule(
            packageId: packageId,
            appName: name,
            action: action == _AccessAction.allow ? 'allow' : 'block',
          ),
        ),
        isCurrent: () => isCurrentVisit(visit),
      );
      ruleSaved = true;
      // The card may be gone by now (#1532), the request is still answered. After a sign-out nothing more is sent.
      if (!stillSignedIn()) return;
      final devices = container
              .read(familyProvider)
              .valueOrNull
              ?.devicesFor(childId) ??
          const <Device>[];
      container.invalidate(rulesProvider(childId));
      container.invalidate(familyProvider);
      container.invalidate(reportSummaryProvider);
      container.invalidate(childInsightsProvider);
      container.invalidate(webHistoryProvider);
      for (final device in devices) {
        container.invalidate(deviceCommandHistoryProvider(device.id));
      }
      await api.post('/v1/alerts/$alertId/ack');
      if (!stillSignedIn()) return;
      await _complete(
        container,
        alertId,
        action == _AccessAction.allow ? 'allowed' : 'kept_blocked',
      );
    } catch (e) {
      if (isCurrentVisit(visit)) {
        setState(() {
          _failed = true;
          _failedAction = action;
          _conflict = e is RulesConflict;
        });
      } else if (!ruleSaved) {
        unsaved.show();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _complete(
    ProviderContainer container,
    String alertId,
    String resolution,
  ) async {
    final at = widget.nowProvider?.call() ?? DateTime.now();
    container.read(alertsSeenProvider.notifier).markAcknowledged(
          alertId,
          reviewed: widget.alert.id == alertId ? widget.alert : null,
        );
    container.invalidate(alertsProvider);
    container.invalidate(unacknowledgedAlertsProvider);
    container.invalidate(unacknowledgedCountProvider);
    if (!mounted) return;
    setState(() {
      _resolution = resolution;
      _resolvedByName = null;
      _resolvedAt = at;
    });
    widget.onResolved?.call(resolution, at);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          accessResolvedSnack(
            l10n: context.l10n,
            resolution: resolution,
            identity: widget.identity,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!isAccessRequestAlert(widget.alert)) return const SizedBox.shrink();
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final actionTextStyle =
        theme.textTheme.labelLarge?.copyWith(fontSize: 13, height: 1);
    final tokens = context.tokens;
    final overview = ref.watch(familyProvider).valueOrNull;
    final parent = overview?.parent;
    final role = parent?.role;
    final permissions = parent?.permissions ?? const <String>[];
    final canAllow = parent != null &&
        (role == 'owner' ||
            (permissions.contains('rules') && permissions.contains('alerts')));
    final canKeepBlocked = canAllow;
    final owner = overview?.parents
            .where((item) =>
                item.role == 'owner' && item.displayName.trim().isNotEmpty)
            .firstOrNull
            ?.displayName ??
        l10n.mfaResetRoleOwner;
    final resolved = widget.alert.acknowledged || _resolution != null;

    // Side by side, enlarged labels don't fit in half a row and their end was cut.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final allowButton = FilledButton(
      key: const ValueKey('access-allow'),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(48, 52),
        textStyle: actionTextStyle,
      ),
      onPressed: _saving ? null : _allow,
      child: _saving && _pendingAction == _AccessAction.allow
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child:
                      CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.accessRequestAllowing,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            )
          : Semantics(
              label: accessAllowSemantics(
                l10n: l10n,
                identity: widget.identity,
              ),
              child: Text(
                l10n.accessRequestAllow,
                maxLines: stacked ? null : 2,
                textAlign: TextAlign.center,
              ),
            ),
    );
    final keepBlockedButton = OutlinedButton(
      key: const ValueKey('access-keep-blocked'),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(48, 52),
        textStyle: actionTextStyle,
      ),
      onPressed: _saving ? null : _keepBlocked,
      child: Semantics(
        label: accessDenySemantics(
          l10n: l10n,
          identity: widget.identity,
        ),
        child: Text(
          l10n.accessRequestKeepBlocked,
          maxLines: stacked ? null : 2,
          textAlign: TextAlign.center,
        ),
      ),
    );

    return Column(
      key: const ValueKey('access-request-actions'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (resolved)
          _ResolvedLine(
            text: accessResolvedLine(
              l10n: l10n,
              resolution: _resolution,
              identity: widget.identity,
              use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
              resolvedByName: _resolvedByName,
              resolvedAt: _resolvedAt,
            ),
            allowed: _resolution == 'allowed',
          )
        else if (!canKeepBlocked)
          _IconLine(
            icon: Icons.lock,
            color: tokens.onSurfaceVariant,
            text: accessReadOnlyLine(l10n: l10n, owner: owner),
            textColor: tokens.onSurfaceVariant,
          )
        else ...[
          if (_failed) ...[
            _IconLine(
              icon: Icons.error,
              color: theme.colorScheme.error,
              text: _conflict
                  ? l10n.rulesChangedTogether
                  : _failedAction == _AccessAction.keepBlocked
                  ? l10n.blockFailed
                  : accessApproveError(l10n: l10n, identity: widget.identity),
              textColor: theme.colorScheme.error,
            ),
            // Urdu letters reach far below the line: with less, large text almost touches the button.
            const SizedBox(height: AppSpace.lg),
          ],
          if (stacked) ...[
            if (canAllow) ...[
              SizedBox(width: double.infinity, child: allowButton),
              const SizedBox(height: AppSpace.sm),
            ],
            SizedBox(width: double.infinity, child: keepBlockedButton),
          ] else
            Row(
              children: [
                if (canAllow) ...[
                  Expanded(child: SizedBox(height: 52, child: allowButton)),
                  const SizedBox(width: AppSpace.sm),
                ],
                Expanded(child: SizedBox(height: 52, child: keepBlockedButton)),
              ],
            ),
        ],
        if (!resolved) ...[
          const SizedBox(height: AppSpace.sm),
          _IconLine(
            icon: Icons.info_outline,
            color: tokens.onSurfaceVariant,
            text:
                accessApproveDisclosure(l10n: l10n, identity: widget.identity),
            textColor: tokens.onSurfaceVariant,
            muted: true,
          ),
        ],
      ],
    );
  }
}

class _ResolvedLine extends StatelessWidget {
  final String text;
  final bool allowed;

  const _ResolvedLine({required this.text, required this.allowed});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = allowed ? tokens.ok : tokens.onSurfaceVariant;
    return _IconLine(
      key: const ValueKey('access-request-resolved'),
      icon: Icons.check_circle_outline,
      color: color,
      text: text,
      textColor: color,
    );
  }
}

class _IconLine extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color textColor;
  final String text;
  final bool muted;

  const _IconLine({
    super.key,
    required this.icon,
    required this.color,
    required this.text,
    required this.textColor,
    this.muted = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            text,
            style: (muted
                    ? Theme.of(context).textTheme.bodySmall
                    : Theme.of(context).textTheme.bodyMedium)
                ?.copyWith(color: textColor),
          ),
        ),
      ],
    );
  }
}

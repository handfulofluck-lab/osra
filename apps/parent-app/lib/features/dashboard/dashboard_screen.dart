import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../children/awaiting_restart_notice.dart';
import '../children/pin_opening_notice.dart';
import '../../core/ltr_isolate.dart';
import '../../api/permission_errors.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../widgets/field_question.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/controls_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/mfa_reset_provider.dart';
import '../../providers/family_deletion_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../../push/notification_permission_service.dart';
import '../../widgets/alerts_off_banner.dart';
import '../settings/timezone_question.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../auth/mfa_reset_approval_screen.dart';
import '../auth/mfa_reset_messages.dart';
import '../auth/sign_out.dart';
import '../children/add_child_p04_screen.dart';
import '../children/child_apps_list.dart' show formatAppLimit;
import '../children/child_platform.dart';
import '../children/consent_step.dart';
import '../children/internet_state.dart';
import '../settings/settings_screen.dart' show p22SettingsEnabledProvider;
import 'family_deletion_card.dart';
import 'home_p07_screen.dart';
import 'child_location_row.dart';
import '../children/birth_date_field.dart';
import '../../core/date_formatting.dart';
import '../../widgets/time_entry.dart' show phoneDayAndClock;

/// Parent dashboard: grid of child cards with live status, pull-to-refresh
/// and a consent-first "Add child" flow.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(p07HomeEnabledProvider)) {
      return const HomeP07Screen();
    }
    final family = ref.watch(familyProvider);
    final unread = ref.watch(alertsBadgeCountProvider);
    // ADR-0031 step 3b: a signed-in owner/co-parent is told on open that
    // someone needs a witness. A guardian's 403 becomes an empty list in the
    // provider, so this is absent rather than an error.
    final pendingResets = ref.watch(mfaResetPendingProvider).valueOrNull ?? const <MfaResetPendingRequest>[];
    final l10n = context.l10n;
    // P-22: read once in build. Watching inside `itemBuilder` happens outside the build phase, which is why
    // the flag-on menu still rendered the four old links.
    final p22Settings = ref.watch(p22SettingsEnabledProvider);
    // Keep the live WS channel subscribed so the activity chips update (#29).
    ref.watch(wsProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.appName),
        actions: [
          IconButton(icon: const Icon(Icons.map_outlined), tooltip: l10n.familyMapTooltip, onPressed: () => context.push('/map')),
          IconButton(
            tooltip: l10n.alertsTooltip,
            onPressed: () => context.push('/alerts'),
            // B3: count badge follows accessibility text scale up to 1.3x so
            // digits stay legible without overlapping the bell or neighbouring AppBar icons.
            icon: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
              ),
              child: Badge(
                isLabelVisible: unread.hasValue && (unread.value ?? 0) > 0,
                label: Text('${unread.value ?? 0}'),
                child: const Icon(Icons.notifications_outlined),
              ),
            ),
          ),
          PopupMenuButton<String>(
            // P-22: when the grouped Settings screen is on, one entry replaces the four links it now holds —
            // otherwise the screen exists but nothing reaches it (Claude, 10:12 UAE: the flag gated nothing).
            onSelected: (v) => context.push(switch (v) {
              'family' => '/family',
              'settings' => '/settings',
              'permissions' => '/settings/permissions',
              'appearance' => '/settings/appearance',
              'mfa' => '/settings/mfa',
              'privacy' => '/settings/privacy',
              'password' => '/settings/password',
              'delete-account' => '/settings/delete-account',
              _ => '/settings/digests',
            }),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'family', child: Text(l10n.familyMembersMenu)),
              if (p22Settings)
                PopupMenuItem(
                  key: const ValueKey('dashboardMenu-settings'),
                  value: 'settings',
                  child: Text(l10n.settingsTitle),
                )
              else ...[
                PopupMenuItem(
                  key: const ValueKey('dashboardMenu-permissions'),
                  value: 'permissions',
                  child: Text(l10n.familyPermissions),
                ),
                PopupMenuItem(value: 'appearance', child: Text(l10n.appearanceMenu)),
                PopupMenuItem(value: 'digests', child: Text(l10n.digestPreferencesMenu)),
                PopupMenuItem(value: 'mfa', child: Text(l10n.mfaMenu)),
                PopupMenuItem(value: 'password', child: Text(l10n.changePasswordMenu)),
              ],
              // P-22 replaces the links that now live inside Settings, and only those. "Privacy and data"
              // arrived on main while this branch was open and has no row in P-22's approved list, so it
              // stays reachable in both states rather than disappearing when the switch is on.
              PopupMenuItem(value: 'privacy', child: Text(l10n.privacyMenu)),
              if (!p22Settings)
                PopupMenuItem(value: 'delete-account', child: Text(l10n.deleteAccountTitle)),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: l10n.signOutTooltip,
            onPressed: () async {
              if (await signOutOrExplain(context, ref) && context.mounted) context.go('/login');
            },
          ),
        ],
      ),
      body: family.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetryView(
          message: friendlyErrorText(l10n, e, () => l10n.familyLoadFailed),
          onRetry: () => ref.invalidate(familyProvider),
        ),
        data: (overview) {
          final showAlertsOff = ref.watch(
            notificationPermissionControllerProvider.select((s) => s.showAlertsOffBanner),
          );
          final setupBanner = _finishSetupBanner(context, ref, overview);
          final banners = <Widget>[
            // It stands above the list here, so with a very large font it scrolls instead of taking the whole page.
            FamilyDeletionCard(
              margin: const EdgeInsetsDirectional.fromSTEB(AppSpace.md, AppSpace.md, AppSpace.md, 0),
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            if (overview.family.timezoneQuestion != null)
              TimeZoneQuestionCard(
                family: overview.family,
                margin: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.md, AppSpace.md, 0),
              ),
            if (showAlertsOff) const AlertsOffBanner(),
            if (pendingResets.isNotEmpty) _pendingApprovalBanner(context, pendingResets),
            if (setupBanner != null) setupBanner,
          ];
          final isWide = MediaQuery.sizeOf(context).width >= 600;
          const listPadding = EdgeInsetsDirectional.only(
            start: AppSpace.md,
            end: AppSpace.md,
            top: AppSpace.md,
            bottom: AppSpace.xxl * 3, // 96 dp clearance for floating "add child" button
          );

          final content = overview.children.isEmpty
              ? ListView(
                  children: [
                    const SizedBox(height: 200),
                    Center(child: Text(l10n.noChildrenYet)),
                  ],
                )
              : !isWide
                  ? ListView.separated(
                      key: const ValueKey('dashboardCardsList'),
                      padding: listPadding,
                      itemCount: overview.children.length,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.md),
                      itemBuilder: (_, i) => ChildCard(child: overview.children[i]),
                    )
                  : ListView.separated(
                      key: const ValueKey('dashboardCardsList'),
                      padding: listPadding,
                      itemCount: (overview.children.length + 1) ~/ 2,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.md),
                      itemBuilder: (_, rowIndex) {
                        final children = overview.children;
                        final first = children[rowIndex * 2];
                        final secondIndex = rowIndex * 2 + 1;
                        final second = secondIndex < children.length ? children[secondIndex] : null;
                        return IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: ChildCard(child: first)),
                              const SizedBox(width: AppSpace.md),
                              Expanded(
                                child: second != null
                                    ? ChildCard(child: second)
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ),
                        );
                      },
                    );
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(familyProvider);
              ref.invalidate(mfaResetPendingProvider);
              ref.invalidate(familyDeletionProvider);
              ref.invalidate(childInternetStatusProvider);
              ref.invalidate(wellbeingProvider);
            },
            child: Column(
              children: [
                ...banners,
                Expanded(child: content),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => openAddChildFlow(context, ref),
        icon: const Icon(Icons.person_add),
        label: Text(l10n.addChild),
      ),
    );
  }

  /// A family reset request that needs this parent's witness, with the
  /// requester's name from `GET /v1/auth/mfa/reset/pending`. The prompt exists
  /// only when the list is non-empty, so a guardian and an empty family see
  /// nothing at all.
  Widget _pendingApprovalBanner(BuildContext context, List<MfaResetPendingRequest> requests) {
    final l10n = context.l10n;
    final first = requests.first;
    final name = first.requesterName.trim().isEmpty ? l10n.mfaResetRoleFamilyMember : first.requesterName;
    final role = mfaResetRoleName(l10n, first.requesterRole);
    return Card(
      margin: const EdgeInsetsDirectional.fromSTEB(AppSpace.md, AppSpace.md, AppSpace.md, 0),
      child: ListTile(
        key: const ValueKey('mfaResetPendingBanner'),
        leading: const Icon(Icons.lock_reset),
        title: Text(l10n.mfaResetPendingBanner(name, role.isEmpty ? l10n.mfaResetRoleFamilyMember : role)),
        subtitle: requests.length > 1 ? Text(l10n.mfaResetPendingMore(requests.length - 1)) : null,
        trailing: TextButton(
          key: const ValueKey('mfaResetPendingReview'),
          onPressed: () => _openApproval(context, first),
          child: Text(l10n.mfaResetPendingReview),
        ),
        onTap: () => _openApproval(context, first),
      ),
    );
  }

  /// Opens the approval prompt with the id and name the pending list gave us.
  void _openApproval(BuildContext context, MfaResetPendingRequest request) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => MfaResetApprovalScreen(
        requestId: request.requestId,
        requesterName: request.requesterName,
        requesterRole: request.requesterRole,
        pendingState: request.state,
        pendingWindowEndsAt: request.windowEndsAt,
      ),
    ));
  }

  /// Persistent "finish setting up" affordance after the wizard was completed
  /// with pairing skipped. It disappears once the server reports a device.
  Widget? _finishSetupBanner(BuildContext context, WidgetRef ref, FamilyOverview overview) {
    final onboarding = ref.watch(onboardingProvider);
    final childId = onboarding.childId;
    if (!onboarding.pairingPending || childId == null) return null;
    Child? child;
    for (final candidate in overview.children) {
      if (candidate.id == childId) child = candidate;
    }
    if (child == null) return null;
    if (overview.devicesFor(child.id).isNotEmpty) return null;

    final l10n = context.l10n;
    final tokens = context.tokens;
    return Card(
      key: const ValueKey('finishSetupBanner'),
      margin: const EdgeInsetsDirectional.fromSTEB(AppSpace.md, AppSpace.md, AppSpace.md, 0),
      color: tokens.surfaceVariant,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.onboardingFinishSetupTitle, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpace.xs),
            Text(l10n.onboardingFinishSetupBody(child.displayName), style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.tonal(
                key: const ValueKey('finishSetupPairNow'),
                onPressed: () => _openPairing(context, ref, child!),
                child: Text(l10n.onboardingPairNow),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openPairing(BuildContext context, WidgetRef ref, Child child) async {
    await context.push('/child/${child.id}/pair');
    if (!context.mounted) return;
    ref.invalidate(familyProvider);
    try {
      final overview = await ref.read(familyProvider.future);
      if (overview.devicesFor(child.id).isNotEmpty) {
        await ref.read(onboardingProvider.notifier).clearPairingPending();
      }
    } catch (_) {
      // The banner stays; the dashboard's retry path is the refresh gesture.
    }
  }
}

/// Grid card for one child: avatar, status pill, battery, location snippet
/// and today's screen-time progress against the daily limit.
class ChildCard extends ConsumerWidget {
  final Child child;
  const ChildCard({super.key, required this.child});

  Color _statusColor(AppTokens tokens, String status) => switch (status) {
        'online' => tokens.ok,
        'locked' => tokens.warn,
        'sos' => tokens.danger,
        _ => tokens.onSurfaceVariant,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final overview = ref.watch(familyProvider).valueOrNull;
    final devices = overview?.devicesFor(child.id) ?? const <Device>[];
    final device = devices.firstOrNull;
    final iphoneOnly = isIphoneOnlyChild(devices);
    final locationValue = ref.watch(locationProvider(child.id));
    final location = locationValue.valueOrNull;
    // #406: a refused location read is not "no location yet" — the child card says so (Claude's ruling).
    final locationRefused = locationValue.hasError && ReadPermissionRequired.isRefusal(locationValue.error!);
    final places = location != null && !locationRefused
        ? ref.watch(geofencesProvider(child.id)).valueOrNull ?? const <Geofence>[]
        : const <Geofence>[];
    final rules = ref.watch(rulesProvider(child.id)).valueOrNull;
    var dailyLimit = rules?.screenTime.dailyLimitMinutes ?? 0;
    var usedMinutes = child.screenTimeTodayMinutes;
    if (child.screenTimeUsageDay != null) {
      final primary = selectPrimaryHomeDevice(devices);
      final history = primary == null
          ? const <DeviceCommand>[]
          : ref.watch(deviceCommandHistoryProvider(primary.id)).valueOrNull ??
              const <DeviceCommand>[];
      final time = computeHomeTimeSummary(
        usedMinutes: usedMinutes,
        usageDay: child.screenTimeUsageDay,
        rules: rules,
        now: ref.watch(clockProvider)(),
        utcOffsetMinutes: overview?.family.utcOffsetMinutes,
        primaryDeviceHistory: history,
      );
      dailyLimit = time.effectiveLimitMinutes;
      usedMinutes = time.usedMinutes;
    }
    final progress = dailyLimit > 0 ? (usedMinutes / dailyLimit).clamp(0.0, 1.0) : 0.0;
    final live = ref.watch(liveActivityProvider)[child.id];
    final wellbeing = ref.watch(wellbeingProvider(child.id)).asData?.value;

    final tokens = context.tokens;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/child/${child.id}'),
        child: Padding(
          padding: const EdgeInsetsDirectional.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      CircleAvatar(child: Text(child.initials)),
                      const SizedBox(width: AppSpace.sm),
                      // B2: no line limit on dashboard card child names so cards expand cleanly.
                      Expanded(
                        child: Text(
                          child.displayName,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  if (live != null && live.isFresh()) ...[
                    const SizedBox(height: AppSpace.xs),
                    LiveActivityChip(childId: child.id, activity: live),
                  ],
                  for (final d in devices.where((d) => d.awaitingRestart))
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.sm),
                      child: AwaitingRestartNotice(device: d, deviceName: d.effectiveName),
                    ),
                  for (final d in devices)
                    PinOpeningNotice(
                      device: d,
                      deviceName: d.effectiveName,
                      padding: const EdgeInsets.only(top: AppSpace.sm),
                    ),
                  const SizedBox(height: AppSpace.sm),
                  Wrap(
                    spacing: AppSpace.sm,
                    runSpacing: AppSpace.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (device != null && !device.awaitingRestart)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            Icons.circle,
                            size: 10,
                            color: device.protectionRemovedWithParentPin
                                ? tokens.warn
                                : _statusColor(tokens, device.status),
                          ),
                          // #601: the server's word, not a local clock rule. There is no string for
                          // `locked`/`sos` (nothing in the API writes them today), so a value that is not
                          // `online` reads as `offline` (unless the server confirmed PIN protection removal).
                          label: Text(
                            device.protectionRemovedWithParentPin
                                ? l10n.statusProtectionRemovedByParentPin
                                : (device.isOnline
                                    ? l10n.statusOnline
                                    : l10n.statusOffline),
                            style: device.protectionRemovedWithParentPin
                                ? TextStyle(color: tokens.warn)
                                : null,
                          ),
                        ),
                      if (device != null && device.batteryPct > 0)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(device.batteryPct <= 20 ? Icons.battery_alert : Icons.battery_std, size: 14),
                          label: Text('${device.batteryPct}%'),
                        ),
                      InternetPill(child: child, devices: devices),
                    ],
                  ),
                  const SizedBox(height: AppSpace.sm),
                  ChildLocationRow(
                    child: child,
                    fix: location,
                    places: places,
                    refused: locationRefused,
                    devices: devices,
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.md),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (iphoneOnly) ...[
                    // #1046 (UI/UX Bureau 7120870405): Apple keeps per-app minutes on the child's
                    // iPhone. Replace the "0 / 120 min" bar with the plain iPhone line while keeping
                    // the daily limit visible.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.phone_iphone,
                          size: 16,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppSpace.xs),
                        Expanded(
                          child: Text(
                            l10n.screenTimeShownOnIphone(firstStrongIsolate(child.displayName)),
                            key: ValueKey('iphoneScreenTime-${child.id}'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                    if (dailyLimit > 0) ...[
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        l10n.appStateLimit(formatAppLimit(l10n, dailyLimit)),
                        key: ValueKey('iphoneDailyLimit-${child.id}'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ] else ...[
                    Builder(
                      builder: (context) {
                        final style = Theme.of(context).textTheme.bodySmall;
                        final valueText = dailyLimit > 0
                            ? l10n.screenTimeValue(usedMinutes, dailyLimit)
                            : l10n.minutesShort(usedMinutes);
                        final screenWidth = MediaQuery.sizeOf(context).width;
                        final isWide = screenWidth >= 600;
                        // ListView horizontal padding (AppSpace.md * 2, plus AppSpace.md col gap on wide) + Card default margin (8) + Card padding (AppSpace.md * 2).
                        final maxContentWidth = isWide
                            ? (screenWidth - AppSpace.md * 3) / 2 - AppSpace.md * 2 - 8
                            : screenWidth - AppSpace.md * 4 - 8;
                        final scaler = MediaQuery.textScalerOf(context);
                        final direction = Directionality.of(context);
                        final labelPainter = TextPainter(
                          text: TextSpan(text: l10n.screenTime, style: style),
                          maxLines: 1,
                          textDirection: direction,
                          textScaler: scaler,
                        )..layout();
                        final labelWidth = labelPainter.width;
                        labelPainter.dispose();
                        final valuePainter = TextPainter(
                          text: TextSpan(text: valueText, style: style),
                          maxLines: 1,
                          textDirection: direction,
                          textScaler: scaler,
                        )..layout();
                        final valueWidth = valuePainter.width;
                        valuePainter.dispose();
                        if (labelWidth + AppSpace.sm + valueWidth <= maxContentWidth) {
                          return Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(l10n.screenTime, style: style),
                              const SizedBox(width: AppSpace.sm),
                              Flexible(child: Text(valueText, style: style, textAlign: TextAlign.end)),
                            ],
                          );
                        }
                        // NOTE: stack end-aligned when tight so neither label nor value truncates with ellipsis at high scale.
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(l10n.screenTime, style: style),
                            const SizedBox(height: AppSpace.xs),
                            Text(valueText, style: style, textAlign: TextAlign.end),
                          ],
                        );
                      },
                    ),
                    if (dailyLimit > 0) ...[
                      const SizedBox(height: AppSpace.xs),
                      LinearProgressIndicator(value: progress),
                    ],
                  ],
                  if (wellbeing != null) ...[
                    const SizedBox(height: AppSpace.sm),
                    WellbeingRow(score: wellbeing),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Feature #29 chip: '● {app} · {minutesToday}m today', green while a
/// `live_activity` WS event is fresh (< 2 min); tapping opens the child detail.
class LiveActivityChip extends StatelessWidget {
  final String childId;
  final LiveActivity activity;
  const LiveActivityChip({super.key, required this.childId, required this.activity});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: () => context.push('/child/$childId'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
        child: Text(
          '● ${context.l10n.liveActivityToday(activity.app, activity.minutesToday)}',
          key: ValueKey('liveChip-$childId'),
          style: Theme.of(context).textTheme.labelMedium?.copyWith(color: tokens.ok),
        ),
      ),
    );
  }
}

/// Feature #28: compact wellbeing score ring (score/100, red < 50, amber < 75,
/// green otherwise) with a tooltip breakdown of the sub-scores.
class WellbeingRow extends StatelessWidget {
  final WellbeingScore score;
  const WellbeingRow({super.key, required this.score});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final l10n = context.l10n;
    // Legacy rings keep their pinned Material thresholds (Colors.red/amber/
    // green in light mode) through the token layer, so the colours can differ
    // per brightness without changing the documented thresholds.
    final color = score.score < 50
        ? tokens.wellbeingLow
        : score.score < 75
            ? tokens.wellbeingMid
            : tokens.wellbeingHigh;
    final breakdown = score.breakdown;
    String part(String label, String k) => '$label: ${breakdown[k] ?? '—'}';
    return Tooltip(
      message: '${part(l10n.wellbeingUsage, 'usage')} · ${part(l10n.wellbeingSocial, 'social')} · '
          '${part(l10n.wellbeingSafety, 'safety')}',
      child: Row(
        children: [
          SizedBox(
            width: 36,
            height: 36,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  value: (score.score / 100).clamp(0.0, 1.0),
                  strokeWidth: 4,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.15),
                ),
                Text(
                  '${score.score}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        height: 1,
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          // NOTE: flexible without ellipsis — wraps cleanly on 320px cards at 2.0 scale.
          Flexible(child: Text(l10n.wellbeingScore(score.score), style: Theme.of(context).textTheme.bodySmall)),
        ],
      ),
    );
  }
}

String? childInternetReceiptLabel(AppLocalizations l10n, ChildInternetStatus status) => switch (status.state) {
      InternetState.inactive => null,
      InternetState.waiting => status.paused ? l10n.internetPausing : l10n.internetResuming,
      InternetState.confirmed => status.paused ? l10n.internetPauseConfirmed : l10n.internetResumeConfirmed,
      InternetState.partial => status.hasAcknowledgedDevice
          ? (status.paused ? l10n.internetPausePartial : l10n.internetResumePartial)
          : (status.paused ? l10n.internetPauseUnconfirmed : l10n.internetResumeUnconfirmed),
    };

/// Only currently paired devices count. A missing command and a command
/// whose receipt is unavailable are different states on the server.
class InternetReceiptDetails extends StatelessWidget {
  final ChildInternetStatus status;
  final Iterable<Device> devices;

  const InternetReceiptDetails({super.key, required this.status, required this.devices});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!status.hasServerRequest || status.receipts.isEmpty) return const SizedBox.shrink();
    final done = status.receipts.values.where((value) => value == 'acked').length;
    final lines = <String>[];
    if (done == status.receipts.length) {
      lines.add(l10n.internetConfirmAll);
    } else {
      if (done > 0) lines.add(l10n.internetConfirmCount(done, status.receipts.length));
      for (final device in devices) {
        final receipt = status.receipts[device.id];
        if (receipt == 'acked' || receipt == null) continue;
        final name = firstStrongIsolate(device.effectiveName);
        lines.add(switch (receipt) {
          'pending' || 'delivered' => l10n.internetWaitingOn(name),
          'failed' || 'expired' || 'unconfirmed' => l10n.internetNotConfirmed(name),
          _ when status.excludedDevices.contains(device.id) => l10n.internetExcluded(name),
          _ => l10n.internetUnavailable(name),
        });
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          Text(line, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant)),
      ],
    );
  }
}

/// Retry the original action across the child’s devices. An acknowledgement
/// for an old request must never become a retry for the opposite action.
Widget internetRetryButton(
  BuildContext context,
  WidgetRef ref,
  Child child,
  ChildInternetStatus status,
  Iterable<Device> devices,
) {
  if (status.state != InternetState.partial ||
      (status.requestId ?? '').isEmpty ||
      !devices.any((d) => deviceRunsControl(d, 'pause_internet'))) {
    return const SizedBox.shrink();
  }
  final l10n = context.l10n;
  return TextButton(
    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
    key: ValueKey('retryInternet-${child.id}'),
    onPressed: () => toggleInternetWithConfirm(context, ref, child, !status.paused, retry: status),
    child: Text(status.paused ? l10n.internetRetryPause : l10n.internetRetryResume),
  );
}

/// Shows the outcome of the latest child-wide pause or resume request.
class InternetPill extends ConsumerWidget {
  final Child child;
  final Iterable<Device> devices;
  const InternetPill({super.key, required this.child, required this.devices});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = (ref.watch(childInternetStatusProvider(child.id)).valueOrNull ??
        const ChildInternetStatus()).forDevices(devices.map((d) => d.id));
    final l10n = context.l10n;
    final tokens = context.tokens;
    final label = childInternetReceiptLabel(l10n, status) ?? l10n.internet;
    final (color, icon) = switch (status.state) {
      InternetState.inactive => (tokens.ok, Icons.wifi),
      InternetState.waiting => (tokens.onSurfaceVariant, Icons.hourglass_empty),
      InternetState.confirmed => status.paused ? (tokens.danger, Icons.wifi_off) : (tokens.ok, Icons.wifi),
      InternetState.partial => (tokens.severityWarningText, Icons.warning_amber),
    };
    final pill = InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: ref.watch(internetPostingProvider(child.id))
          ? null
          : () => toggleInternetWithConfirm(context, ref, child, status.paused),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: color),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: AppSpace.xs),
            Flexible(
              child: Semantics(
                liveRegion: status.state != InternetState.inactive,
                child: Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color)),
              ),
            ),
          ],
        ),
      ),
    );
    if (!status.hasServerRequest) return pill;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        pill,
        InternetReceiptDetails(status: status, devices: devices),
        internetRetryButton(context, ref, child, status, devices),
        if (status.state == InternetState.partial)
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => context.push('/child/${child.id}/commands'),
            child: Text(l10n.commandDeliveryTitle),
          ),
      ],
    );
  }
}

/// Family Link style confirm dialog for the internet pill; POSTs the toggle
/// only on confirm.
Future<void> toggleInternetWithConfirm(
  BuildContext context, WidgetRef ref, Child child, bool paused, {ChildInternetStatus? retry}
) async {
  final l10n = context.l10n;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(paused ? l10n.resumeInternetTitle(child.displayName) : l10n.pauseInternetTitle(child.displayName)),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (retry != null) Text(retry.paused ? l10n.internetRetryPauseSentence : l10n.internetRetryResumeSentence),
          Text(paused ? l10n.resumeInternetBody : l10n.pauseInternetBody),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l10n.cancel)),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(paused ? l10n.resume : l10n.pause)),
      ],
    ),
  );
  if (confirmed != true || !context.mounted || ref.read(internetPostingProvider(child.id))) return;
  final unsent = UnsavedChildNotice.internet(context, childId: child.id, pause: !paused);
  try {
    if (retry != null) {
      // Join an active read or check again even if no live update arrived.
      final provider = childInternetStatusProvider(child.id);
      final current = await (ref.read(provider).isLoading
          ? ref.read(provider.future)
          : ref.refresh(provider.future));
      if (!context.mounted || ref.read(internetPostingProvider(child.id))) return;
      final family = ref.exists(familyProvider) ? ref.read(familyProvider) : null;
      if (family != null && (family.isLoading || !family.hasValue || family.hasError)) return;
      final paired = family?.requireValue.devicesFor(child.id).map((device) => device.id).toSet();
      if (!retry.canRepeatOn(current, paired ?? retry.receipts.keys.toSet())) return;
    }
    if (paused) {
      await resumeInternet(ref, child.id);
    } else {
      await pauseInternet(ref, child.id);
    }
  } catch (e) {
    // #441 review: the pill is the main entry to pause/resume, so it needs the same sentence as the
    // device card — and it must not print `ControlsRefusal(428)`, which is what '$e' became.
    if (context.mounted && pageIsShown(context)) {
      showErrorSnackBar(
        context,
        friendlyErrorText(l10n, e is ControlsRefusal ? e.error : e, () => l10n.internetChangeFailed),
      );
    } else {
      unsent.show();
    }
  }
}

void openAddChildFlow(BuildContext context, WidgetRef ref) {
  if (ref.read(p04AddChildEnabledProvider)) {
    final jurisdiction = ref.read(authProvider).family?.region;
    if (jurisdiction == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => AddChildP04Screen(jurisdiction: jurisdiction),
    ));
    return;
  }
  showDialog(context: context, builder: (_) => const AddChildDialog());
}

/// Two-step add-child dialog: parental consent first (the parent's declaration tick-box, #1291, and the
/// jurisdiction matching the family region), then the child's details.
/// Issue #437 review: the one consent refusal a *creation* dialog can act on. The child does not exist
/// yet, so "open Parental consent on the child's page" would point at a page that is not there — the
/// fix is the dialog's own region dropdown, and the sentence names the region the server expected.
String? addChildConsentRegionError(AppLocalizations l10n, DioException e) {
  final region = consentRefusalRegionLabel(l10n, e);
  return region == null ? null : l10n.addChildConsentRegion(region);
}

class AddChildDialog extends ConsumerStatefulWidget {
  const AddChildDialog({super.key});

  @override
  ConsumerState<AddChildDialog> createState() => _AddChildDialogState();
}

class _AddChildDialogState extends ConsumerState<AddChildDialog> {
  final _name = TextEditingController();
  DateTime? _birthDate;
  String? _birthDateError;
  bool _affirmed = false;
  late String _jurisdiction;
  bool _consentDone = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _jurisdiction = ref.read(authProvider).family?.region ?? 'US';
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Advance from the consent step to the child-details step. The consent is
  /// submitted together with the child in [_createChild] (single atomic POST).
  void _recordConsent() => setState(() => _consentDone = true);

  Future<void> _createChild() async {
    // #1372: every age rule reads this date, so without one say so and send nothing.
    final birthDate = _birthDate;
    if (birthDate == null) {
      setState(() => _birthDateError = context.l10n.birthDateRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(apiClientProvider).raw.post('/v1/family/children', data: {
        'displayName': _name.text.trim(),
        'birthDate': dayKey(birthDate),
        'consent': {
          'method': kConsentDeclarationMethod,
          'jurisdiction': _jurisdiction,
          'shownText': ChildConsentText.add.shownIn(context.l10n),
        },
      });
      ref.invalidate(familyProvider);
      if (mounted) Navigator.of(context).pop();
    } on DioException catch (e) {
      // Issue #437 review: this is child *creation*, so the child's own Parental consent page does not
      // exist yet — the generic consent sentences would point at a page that is not there. The one case
      // worth a sentence is the region mismatch, because the dialog has a region dropdown and the fix
      // is to pick the family's.
      setState(() => _error = addChildConsentRegionError(context.l10n, e) ??
          friendlyErrorText(context.l10n, e, () => context.l10n.onboardingChildFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final l10n = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(_consentDone ? l10n.childDetails : l10n.parentalConsent),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
            if (!_consentDone) ...[
              // The notice and the declaration tick-box are shared with the consent screen's "give
              // consent again" action (#437 part B, #1291), so the wording cannot drift between the
              // places a parent consents.
              GuardianDeclaration(
                affirmed: _affirmed,
                onChanged: (v) => setState(() => _affirmed = v),
                notice: l10n.consentNotice,
              ),
              const SizedBox(height: AppSpace.md),
              FieldQuestion(
                text: l10n.jurisdictionLabel,
                child: DropdownButtonFormField<String>(
                key: const ValueKey('addChildJurisdiction'),
                initialValue: _jurisdiction,
                // #874 B6 (UI/UX Bureau): `isExpanded` false sized the button to its widest item, so at
                // 200 % text the field overflowed by 27 px (82 px at 320 px / 200 %). Expanded, the label
                // is laid out inside the field; the `selectedItemBuilder` below lets it wrap there instead
                // of being cut, which is what «رسالة نصية مع تأكيد» needed on the consent-method field.
                isExpanded: true,
                // #874: the default `isDense: true` caps the field at 48 px and clips the wrapped
                // selected value at AR 320 / 200 % (Arabic Language Bureau's frame).
                isDense: false,
                decoration: const InputDecoration(border: OutlineInputBorder()),
                items: [
                  DropdownMenuItem(value: 'US', child: Text(l10n.regionUS)),
                  DropdownMenuItem(value: 'EU', child: Text(l10n.regionEU)),
                  DropdownMenuItem(value: 'UK', child: Text(l10n.regionUK)),
                  DropdownMenuItem(value: 'OTHER', child: Text(l10n.regionOther)),
                ],
                // Same order as `items`: the family region is a place name, so the selected value may take
                // two lines rather than one line with an ellipsis.
                selectedItemBuilder: (context) => [
                  Text(l10n.regionUS),
                  Text(l10n.regionEU),
                  Text(l10n.regionUK),
                  Text(l10n.regionOther),
                ],
                onChanged: (v) => setState(() => _jurisdiction = v ?? 'US'),
                ),
              ),
            ] else ...[
              TextField(
                controller: _name,
                decoration: InputDecoration(labelText: l10n.childNameLabel, border: const OutlineInputBorder()),
              ),
              const SizedBox(height: AppSpace.md),
              BirthDateField(
                key: const ValueKey('addChildBirthDate'),
                width: FittingLabel.dialogFieldWidth(context),
                value: _birthDate,
                enabled: !_busy,
                errorText: _birthDateError,
                onChanged: (date) => setState(() {
                  _birthDate = date;
                  _birthDateError = null;
                }),
              ),
            ],
          if (_error != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(_error!, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger)),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        // #1291: Continue stays off until the declaration is ticked; a screen reader is told why.
        Semantics(
          hint: _affirmed ? null : l10n.p04GuardianRequired,
          child: FilledButton(
            onPressed: _busy || !_affirmed ? null : (_consentDone ? _createChild : _recordConsent),
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_consentDone ? l10n.addChild : l10n.continueLabel),
          ),
        ),
      ],
    );
  }
}

/// Formats a device last-seen timestamp for display in the app locale.
String formatLastSeen(BuildContext context, DateTime? lastSeen) => lastSeen == null
    ? context.l10n.never
    : phoneDayAndClock(context, lastSeen);

import 'dart:async';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart' show kMinFlingVelocity;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../app_messenger.dart';
import '../onboarding/setup_routine_screen.dart';
import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/command_in_flight.dart';
import '../../core/digits.dart';
import '../../core/limit_duration.dart';
import '../../core/ltr_isolate.dart';
import '../../widgets/time_entry.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/play_protect_update_card.dart';
import '../../l10n/l10n.dart';
import 'command_messages.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/family_provider.dart';
import '../rules/rules_behind_banner.dart';
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../settings/authenticator_needed.dart';
import '../../widgets/layout_helpers.dart';
import '../../widgets/leave_unsaved.dart';
import '../../widgets/fitting_text.dart';
import '../dashboard/dashboard_screen.dart' show formatLastSeen;
import '../pairing/add_computer_screen.dart';
import '../pairing/computer_target.dart';
import '../pairing/pair_qr_screen.dart';
import '../alerts/access_request_actions.dart';
import '../alerts/alert_acknowledge_button.dart';
import '../alerts/alert_detail_screen.dart';
import '../alerts/app_alert_presentation.dart';
import '../alerts/blocked_attempt_text.dart';
import '../alerts/time_request_actions.dart';
import '../alerts/suggestive_site_action.dart';
import '../rules/active_window.dart';
import '../social/social_screen.dart' show SocialSectionsView, socialAppLabel;
import '../social/chat_identity_uncertainty.dart';
import '../map/child_location_view.dart';
import 'app_groups_section.dart';
import 'child_apps_list.dart';
import 'child_platform.dart';
import 'child_shortcuts_bar.dart';
import 'iphone_app_details_card.dart';
import 'command_history_screen.dart' show formatCommandTime;
import 'reset_pin_screen.dart';
import 'device_control_state.dart';
import 'edit_birth_date_sheet.dart';
import 'command_queued_snack.dart';
import 'pending_command_watcher.dart';
import 'about_device_sheet.dart';
import 'awaiting_restart_notice.dart';
import 'computer_zone_question.dart';
import 'pin_opening_notice.dart';
import 'phone_setup_section.dart';
import 'rename_device_sheet.dart';
import 'update_windows_notice.dart';
import '../social/social_direction.dart';
import '../social/social_draft.dart';
import '../rules/rules_editor_screen.dart' show displayTimeOnPhoneClock, parseTime;
import 'birth_date_field.dart';

/// The server asks for the same permission (`PATCH /v1/family/children/:id`).
bool _canEditChild(FamilyOverview? overview) =>
    overview?.parent.role == 'owner' || overview?.parent.permissions.contains('rules') == true;

/// Whether the top bar shows the whole name and the date of birth on one line each, beside the pencil if there is
/// one. When it can't, Overview keeps its name card, which has no line limit.
bool _titleFitsTopBar(BuildContext context, Child child, {required bool canEdit}) {
  final theme = Theme.of(context).textTheme;
  final media = MediaQuery.of(context);
  // Back button, avatar, its gap, the pencil and the end margin.
  final room = media.size.width - media.padding.horizontal - kToolbarHeight - 40 - AppSpace.md - AppSpace.lg -
      (canEdit ? kMinInteractiveDimension : 0);
  bool fits(String text, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width <= room;
  }

  return fits(child.displayName, theme.titleLarge) && fits(childBornText(context, child), theme.bodySmall);
}

/// Opens the sheet that corrects the date of birth. On the page once: in the top bar, or on the name card.
class _EditBirthDateButton extends StatelessWidget {
  final Child child;
  const _EditBirthDateButton({required this.child});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const ValueKey('editBirthDate'),
        icon: const Icon(Icons.edit_outlined),
        tooltip: context.l10n.editBirthDateTitle,
        onPressed: () => showEditBirthDateSheet(context, child),
      );
}

/// Per-child detail view with Overview / Apps / Social / Location / Alerts tabs.
class ChildDetailScreen extends ConsumerStatefulWidget {
  final String childId;

  /// Which tab opens first (0 Overview … 3 Location). The dashboard's place line opens Location (Bureau #1004).
  final int initialTab;
  const ChildDetailScreen(
      {super.key, required this.childId, this.initialTab = 0});

  /// The Location tab's index, for `/child/:id?tab=location`.
  static const int locationTab = 3;

  /// The Social tab's index.
  static const int socialTab = 2;

  @override
  ConsumerState<ChildDetailScreen> createState() => _ChildDetailScreenState();
}

class _ChildDetailScreenState extends ConsumerState<ChildDetailScreen> with SingleTickerProviderStateMixin {
  String get childId => widget.childId;
  SocialDraft _social = SocialDraft();
  double _swiped = 0;
  bool _unsaved = false;

  // #2550: another tab takes the Social tab apart, so unsaved choices there are asked about first.
  late final _AskingTabController _tabs = _AskingTabController(
    length: 5,
    vsync: this,
    initialIndex: widget.initialTab.clamp(0, 4),
    unsaved: () => _unsaved,
    leave: () async {
      if (!await confirmLeaveUnsaved(context) || !mounted) return false;
      _social.discard();
      return true;
    },
  );

  @override
  void didUpdateWidget(covariant ChildDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childId == widget.childId) return;
    _social.dispose();
    _social = SocialDraft();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _social.dispose();
    super.dispose();
  }

  /// A swipe to a neighbouring tab goes the same way as a tap on its name.
  void _swipeEnded(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    final far = _swiped.abs() > context.size!.width / 3;
    if (speed.abs() < kMinFlingVelocity && !far) return;
    final towardsEnd = (speed.abs() < kMinFlingVelocity ? _swiped : speed) < 0;
    final next = _tabs.index + (towardsEnd == (Directionality.of(context) == ui.TextDirection.ltr) ? 1 : -1);
    if (next >= 0 && next < _tabs.length) _tabs.animateTo(next);
  }

  @override
  Widget build(BuildContext context) {
    final stored = ref.watch(rulesProvider(childId)).valueOrNull;
    return ListenableBuilder(
      listenable: _social,
      builder: (context, _) {
        _unsaved = _social.hasUnsaved(stored);
        return LeaveUnsavedGuard(
          unsaved: _unsaved,
          onDiscard: _social.discard,
          child: _page(context),
        );
      },
    );
  }

  Widget _page(BuildContext context) {
    // #935: keep the live /v1/ws channel subscribed so `command_acked` updates delivery status immediately.
    ref.watch(wsProvider);
    final overview = ref.watch(familyProvider).valueOrNull;
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final child = overview?.children.where((c) => c.id == childId).firstOrNull;
    final devices = [
      for (final d in overview?.devicesFor(childId) ?? const <Device>[])
        resolveDeviceDisplayName(d, renameOverrides),
    ];
    final rulesBehind = child != null &&
        child.rulesVersion != null &&
        child.appliedRulesVersion != null &&
        child.appliedRulesVersion! < child.rulesVersion!;
    final l10n = context.l10n;
    final shortcuts = ChildShortcutsLayout.of(context);
    final compact = shortcuts.shape == ChildShortcutsShape.compact;
    return PendingCommandWatcher(
      deviceIds: [for (final d in devices) d.id],
      rulesBehind: rulesBehind,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context)
              .scale(kToolbarHeight + AppSpace.lg),
          title: compact || child == null
              // NOTE: ellipsis at 1.35/2.0 text scale is accepted here because the full name stands in Overview directly below.
              ? Text(
                  child?.displayName ?? l10n.childFallback,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                )
              : _ChildTitle(child: child, canEdit: _canEditChild(overview)),
          titleSpacing: compact || child == null ? null : 0,
          actions: compact ? [ChildShortcutsMenu(childId: childId)] : null,
          // NOTE: scrollable — five labels no longer fit at 320px width; height scales with text (B4).
          bottom: ChildShortcutsBar(
            childId: childId,
            layout: shortcuts,
            tabs: FadingScrollableTabBar(
              tabBar: TabBar(
                controller: _tabs,
                isScrollable: true,
                // Start-aligned and a little closer together, so that Alerts is on screen on a 390 px phone.
                tabAlignment: TabAlignment.start,
                labelPadding: const EdgeInsets.symmetric(horizontal: 13),
                tabs: FadingScrollableTabBar.scaledTabs(context, [
                  l10n.tabOverview,
                  l10n.tabApps,
                  l10n.tabSocial,
                  l10n.tabLocation,
                  l10n.tabAlerts,
                ]),
              ),
            ),
          ),
        ),
        body: GestureDetector(
          onHorizontalDragStart: _unsaved ? (_) => _swiped = 0 : null,
          onHorizontalDragUpdate: _unsaved ? (d) => _swiped += d.primaryDelta ?? 0 : null,
          onHorizontalDragEnd: _unsaved ? _swipeEnded : null,
          child: TabBarView(
          controller: _tabs,
          physics: _unsaved ? const NeverScrollableScrollPhysics() : null,
          children: [
            _OverviewTab(childId: childId, onOpenSocial: () => _tabs.animateTo(ChildDetailScreen.socialTab)),
            // #1220: rule snackbars belong to the Apps tab, not the detail route.
            // A messenger and surface of its own keep them here, so switching
            // tabs or opening the Web filter editor takes the snackbar off
            // screen with the tab instead of re-hosting it on the next screen.
            ScaffoldMessenger(
              child: Scaffold(
                backgroundColor: Colors.transparent,
                body: _AppsTab(childId: childId),
              ),
            ),
            SocialSectionsView(childId: childId, draft: _social),
            _LocationTab(childId: childId),
            _AlertsTab(childId: childId),
          ],
          ),
        ),
      ),
    );
  }
}

/// Asks [leave] before it goes to another tab while [unsaved] is true. The tab stays where it is meanwhile.
class _AskingTabController extends TabController {
  _AskingTabController({
    required super.length,
    required super.vsync,
    super.initialIndex,
    required this.unsaved,
    required this.leave,
  });

  final bool Function() unsaved;
  final Future<bool> Function() leave;

  @override
  void animateTo(int value, {Duration? duration, Curve curve = Curves.ease}) {
    if (value == index || !unsaved()) return super.animateTo(value, duration: duration, curve: curve);
    leave().then((go) {
      if (go) super.animateTo(value, duration: duration, curve: curve);
    });
  }
}

/// Who the page is about: avatar, name, date of birth and its pencil in the top bar.
class _ChildTitle extends StatelessWidget {
  final Child child;
  final bool canEdit;
  const _ChildTitle({required this.child, required this.canEdit});

  @override
  Widget build(BuildContext context) {
    final fits = _titleFitsTopBar(context, child, canEdit: canEdit);
    return Row(
      children: [
        ExcludeSemantics(child: CircleAvatar(child: Text(child.initials))),
        const SizedBox(width: AppSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(child.displayName, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (fits)
                Text(
                  childBornText(context, child),
                  maxLines: 1,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
                ),
            ],
          ),
        ),
        if (fits && canEdit) _EditBirthDateButton(child: child),
      ],
    );
  }
}

class _OverviewTab extends ConsumerWidget {
  final String childId;
  final VoidCallback onOpenSocial;
  const _OverviewTab({required this.childId, required this.onOpenSocial});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final overview = ref.watch(familyProvider).valueOrNull;
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final child = overview?.children.where((c) => c.id == childId).firstOrNull;
    final devices = [
      for (final d in overview?.devicesFor(childId) ?? const <Device>[])
        resolveDeviceDisplayName(d, renameOverrides),
    ];
    final iphoneOnly = isIphoneOnlyChild(devices);
    final rules = ref.watch(rulesProvider(childId)).valueOrNull;
    final dailyLimit = rules?.screenTime.dailyLimitMinutes ?? 0;
    final canManageDevices = overview?.parent.role == 'owner' ||
        overview?.parent.permissions.contains('devices') == true;
    final canEditChild = _canEditChild(overview);
    final compact = ChildShortcutsLayout.of(context).shape == ChildShortcutsShape.compact;
    if (overview == null)
      return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      // #876: the delivery line on this tab had no way to be refreshed by hand — pulling down did nothing.
      onRefresh: () async {
        ref.invalidate(familyProvider);
        for (final device in devices) {
          ref.invalidate(deviceCommandHistoryProvider(device.id));
        }
      },
      child: SingleChildScrollView(
        // The pull gesture needs something scrollable even when the content fits: `AlwaysScrollable` keeps it
        // working on a short page and at a large text scale alike.
        physics: const AlwaysScrollableScrollPhysics(),
        // #1427: add the bottom system inset so the trailing Remove child button clears Android's 3-button nav bar.
        padding: EdgeInsetsDirectional.fromSTEB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.lg + MediaQuery.paddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Karim 5 Dec (parent build 1881): devices are the first thing on Overview; the name, Edit Rules and
            // Social monitoring shortcuts follow below them.
            // NOTE: Wrap instead of Row — the header overflowed on 320px-wide screens.
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l10n.devices,
                    style: Theme.of(context).textTheme.titleMedium),
                TextButton.icon(
                  onPressed: () => _pairDevice(context, ref, childId),
                  icon: const Icon(Icons.phonelink_setup, size: 18),
                  label: Text(l10n.pairADevice),
                ),
                if (ref.watch(computersOnOfferProvider) case final computers when computers.isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('addComputerButton'),
                    onPressed: () => _pairDevice(context, ref, childId,
                        screen: AddComputerScreen(childId: childId, computers: computers)),
                    icon: const Icon(Icons.computer, size: 18),
                    label: Text(l10n.addComputer),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            if (devices.isEmpty)
              Card(
                  child: ListTile(
                      leading: const Icon(Icons.devices_other),
                      title: Text(l10n.noDevicesRegistered)))
            else
              for (final d in devices)
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Icon(devicePlatformIcon(d.platform)),
                        title: Text(
                          d.effectiveName,
                          key: ValueKey('deviceCardTitle-${d.id}'),
                        ),
                        subtitle: Text(
                          formatDeviceCardSubtitle(
                            device: d,
                            platformLabel: formatDevicePlatformLabel(
                                d.platform, d.osVersion),
                            statusLabel: _statusLabel(context, d),
                          ),
                          key: ValueKey('deviceCardSubtitle-${d.id}'),
                        ),
                        // #1687: every parent who sees the card reaches "About this device"; the
                        // manage entries appear only for a parent who can manage devices.
                        trailing: PopupMenuButton<String>(
                                key: ValueKey('deviceActionsMenu-${d.id}'),
                                tooltip: MaterialLocalizations.of(context)
                                    .showMenuTooltip,
                                icon: const Icon(Icons.more_vert),
                                onSelected: (value) {
                                  if (value == 'about') {
                                    showAboutDeviceSheet(context, d);
                                  } else if (value == 'rename') {
                                    _renameDevice(context, ref, d);
                                  } else if (value == 'resetPin') {
                                    openResetPin(context, d);
                                  } else if (value == 'remove') {
                                    _confirmRemoveDevice(context, ref, d);
                                  }
                                },
                                itemBuilder: (menuContext) {
                                  final errorColor = Theme.of(menuContext)
                                      .colorScheme
                                      .error;
                                  return <PopupMenuEntry<String>>[
                                    if (canManageDevices)
                                    PopupMenuItem(
                                      key: ValueKey('renameDeviceMenuItem-${d.id}'),
                                      value: 'rename',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.edit_outlined, size: 20),
                                          const SizedBox(width: AppSpace.sm),
                                          Flexible(child: Text(l10n.renameDevice)),
                                        ],
                                      ),
                                    ),
                                    PopupMenuItem(
                                      key: ValueKey('aboutDeviceMenuItem-${d.id}'),
                                      value: 'about',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.info_outline, size: 20),
                                          const SizedBox(width: AppSpace.sm),
                                          Flexible(child: Text(l10n.aboutDeviceMenu)),
                                        ],
                                      ),
                                    ),
                                    if (canManageDevices)
                                    PopupMenuItem(
                                      key: ValueKey('resetPinMenuItem-${d.id}'),
                                      value: 'resetPin',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.pin_outlined, size: 20),
                                          const SizedBox(width: AppSpace.sm),
                                          Flexible(child: Text(l10n.commandResetPin)),
                                        ],
                                      ),
                                    ),
                                    if (canManageDevices) const PopupMenuDivider(),
                                    if (canManageDevices)
                                    PopupMenuItem(
                                      key: ValueKey('removeDeviceMenuItem-${d.id}'),
                                      value: 'remove',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.delete_outline,
                                              size: 20, color: errorColor),
                                          const SizedBox(width: AppSpace.sm),
                                          Flexible(
                                            child: Text(
                                              l10n.removeDevice,
                                              style: TextStyle(color: errorColor),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ];
                                },
                              ),
                      ),
                      if (d.awaitingRestart)
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
                          child: AwaitingRestartNotice(device: d),
                        ),
                      ComputerZoneQuestion(
                        device: d,
                        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
                      ),
                      PinOpeningNotice(
                        device: d,
                        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
                      ),
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                            AppSpace.lg, 0, AppSpace.lg, AppSpace.xs),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                  l10n.lastSeenLabel(
                                      formatLastSeen(context, d.lastSeen)),
                                  style: Theme.of(context).textTheme.bodySmall),
                              if (d.batteryPct > 0)
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  avatar: Icon(
                                      d.batteryPct <= 20
                                          ? Icons.battery_alert
                                          : Icons.battery_std,
                                      size: 14),
                                  label: Text('${d.batteryPct}%'),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (PhoneSetupSection.childIsAdministrator(d))
                        Padding(
                          key: ValueKey('deviceAdminWarning-${d.id}'),
                          padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.admin_panel_settings_outlined, size: 18, color: context.tokens.warn),
                              const SizedBox(width: AppSpace.xs),
                              Expanded(
                                child: Text(l10n.p06AdminWarning(firstStrongIsolate(child?.displayName ?? '')),
                                    style: Theme.of(context).textTheme.bodyMedium),
                              ),
                            ],
                          ),
                        ),
                      // M4 (#1305): device permission list (PhoneSetupSection) moved to Settings > Permissions.
                      // #1646: when a Child Full update is waiting, show the Play Protect walkthrough card
                      // with current vs ready version directly on the device card.
                      if (d.setup?.pendingUpdate case final pending? when showsFullChildHelp)
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                              AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.sm),
                          child: PlayProtectUpdateCard.updateWaiting(
                            childName: child?.displayName,
                            pendingUpdate: pending,
                          ),
                        ),
                      if (!d.awaitingRestart && (d.setup?.windowsTooOld ?? false))
                        const Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.sm),
                          child: UpdateWindowsNotice(),
                        ),
                      // ADR-0037 PR B3c: the iPhone's app groups, each with a Block switch.
                      AppGroupsSection(device: d),
                      // Plan 3.6: the latest command's real state, straight from the
                      // durable queue. An unacked command is never described as sent.
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                            AppSpace.lg, 0, AppSpace.lg, AppSpace.xxs),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: _DeviceDeliverySummary(device: d),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                            AppSpace.sm, 0, AppSpace.sm, 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // #969: name the scope of each group, so a parent knows which commands reach one
                            // handset and which reach the family.
                            // U60 (#650, 7119037302): 2-column tonal action grid with 48 dp targets. U59's
                            // Pause/Resume pair is retired: it sent a whole-phone block under a word now
                            // reserved for the internet (#1317 review, Claude's 12:20 ruling).
                            _ScopeLabel(
                              key: const ValueKey('scopeThisDevice'),
                              label: l10n.scopeThisDevice,
                            ),
                            const SizedBox(height: AppSpace.xs),
                            _DeviceActionsSection(
                              childId: childId,
                              device: d,
                              onSend: (command, {ringId}) => sendDeviceCommand(
                                  context, ref, d, command, ringId: ringId),
                              onOpenHistory: () =>
                                  context.push('/child/$childId/commands'),
                            ),
                            // #969: a queued command is not a done command. This line names this handset and says
                            // which state it is in; the wording is the Arabic Language Bureau's per-device copy, not
                            // the command-history keys, which describe a delivery state rather than a device.
                            _DeviceControlLine(deviceId: d.id),
                            // #1317 review (Claude's 12:20 placement ruling): the child-wide internet action
                            // is gone from the device card. The child card on the home screen keeps it, and
                            // this card now offers only what reaches this handset (#1305 item 2).
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            // #1290: owed after a skipped "Daily routine" step; renders nothing otherwise. Below the devices,
            // which stay first on Overview (Karim, 5 Dec).
            if (child != null) ...[
              const SizedBox(height: AppSpace.sm),
              SetupRoutineCard(childId: childId, childName: child.displayName),
            ],
            const SizedBox(height: AppSpace.sm),
            if (child != null) ...[
              // The top bar carries the name and date of birth; this card stays only where the bar can't show them whole.
              if (compact || !_titleFitsTopBar(context, child, canEdit: canEditChild)) Card(
                key: const ValueKey('overviewNameCard'),
                child: ListTile(
                  leading: isLargeText(context) ? null : CircleAvatar(child: Text(child.initials)),
                  title: Text(child.displayName),
                  subtitle: Text(childBornText(context, child)),
                  trailing: canEditChild ? _EditBirthDateButton(child: child) : null,
                ),
              ),
              if (iphoneOnly) ...[
                const SizedBox(height: AppSpace.sm),
                // #1046 (UI/UX Bureau 7120870405): on the child profile, show the plain iPhone
                // screen-time line and keep the daily limit visible.
                Card(
                  key: const ValueKey('childProfileIphoneScreenTimeCard'),
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.phone_iphone,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.screenTimeShownOnIphone(firstStrongIsolate(child.displayName)),
                                key: const ValueKey('childProfileIphoneScreenTime'),
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                              if (dailyLimit > 0) ...[
                                const SizedBox(height: AppSpace.xxs),
                                Text(
                                  l10n.appStateLimit(formatAppLimit(l10n, dailyLimit)),
                                  key: const ValueKey('childProfileDailyLimit'),
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (compact) ...[
                const SizedBox(height: AppSpace.sm),
                ChildShortcutsList(childId: childId),
                const SizedBox(height: AppSpace.sm),
              ],
            ],
            // NOTE: simplest entry — the chevron jumps to the Social tab instead
            // of pushing the standalone /child/:id/social route.
            Card(
              child: ListTile(
                leading: isLargeText(context) ? null : const Icon(Icons.forum_outlined),
                contentPadding: isLargeText(context) ? const EdgeInsets.symmetric(horizontal: AppSpace.md) : null,
                horizontalTitleGap: isLargeText(context) ? AppSpace.sm : null,
                title: Text(l10n.socialMonitoringTitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: onOpenSocial,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            _BonusTimeCard(childId: childId),
            const SizedBox(height: AppSpace.sm),
            _WindDownCard(childId: childId),
            const SizedBox(height: AppSpace.sm),
            // Plan 3.7: the consent record and the withdrawal flow. Kept at the
            // end so the cards above keep their existing position at 320 px.
            Card(
              child: ListTile(
                key: const ValueKey('consentScreenTile'),
                leading: isLargeText(context) ? null : const Icon(Icons.verified_user_outlined),
                contentPadding: isLargeText(context) ? const EdgeInsets.symmetric(horizontal: AppSpace.md) : null,
                horizontalTitleGap: isLargeText(context) ? AppSpace.sm : null,
                title: Text(l10n.parentalConsent),
                subtitle: Text(l10n.consentRecordSummary),
                trailing: const Icon(Icons.arrow_forward, size: 18),
                onTap: () => context.push('/child/$childId/consent'),
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            // #1129: owner-only Remove child entry point (UI/UX Bureau 7168391355).
            // Hidden (not disabled) for co-parents and guardians; sits below a divider at the end.
            if (overview.parent.role == 'owner' && child != null) ...[
              const SizedBox(height: AppSpace.md),
              const Divider(),
              const SizedBox(height: AppSpace.xs),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  key: const ValueKey('removeChildEntryButton'),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                    minimumSize: const Size(double.infinity, 48),
                  ),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(
                    l10n.deleteChildButton(
                      firstStrongIsolate(child.displayName),
                    ),
                    textAlign: TextAlign.center,
                  ),
                  onPressed: () => context.push(
                    '/child/$childId/remove',
                    extra: child.displayName,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The server's judgement (`Device.status`), never a clock rule on this phone (#601).
  static String _statusLabel(BuildContext context, Device d) =>
      d.awaitingRestart ? '' : (d.isOnline ? context.l10n.statusOnline : context.l10n.statusOffline);
}

/// `#1305` work item 2: one handset's internet pause state, read from the same durable queue.
@immutable
class DeviceInternetControlState {
  /// True only when the newest acknowledged internet command on this handset is `pause_internet`.
  final bool paused;

  /// True when the newest internet command overall is `pending` or `delivered`.
  final bool waiting;

  /// The waiting command (`'pause_internet'` or `'resume_internet'`) when [waiting] is true.
  final String? pendingCommand;

  const DeviceInternetControlState({
    required this.paused,
    required this.waiting,
    this.pendingCommand,
  });

  /// The action this handset's control sends next.
  String get activeCommand => paused ? 'resume_internet' : 'pause_internet';
}

DeviceInternetControlState resolveDeviceInternetControlState(
        List<DeviceCommand> history) =>
    _resolveToggleControlState(history, 'pause_internet', 'resume_internet');

/// One server-confirmed two-command toggle, read from the durable queue: only the newest `acked`
/// command flips the label, and only the newest command overall decides waiting (the #969 F1 rule).
DeviceInternetControlState _resolveToggleControlState(
    List<DeviceCommand> history, String onCommand, String offCommand) {
  DeviceCommand? newest;
  DeviceCommand? newestAcked;
  for (final c in history) {
    if (c.type != onCommand && c.type != offCommand) continue;
    final after = newest?.createdAt;
    if (newest == null ||
        after == null ||
        (c.createdAt?.isAfter(after) ?? false)) {
      newest = c;
    }
    if (c.status == 'acked') {
      final ackAfter = newestAcked?.createdAt;
      if (newestAcked == null ||
          ackAfter == null ||
          (c.createdAt?.isAfter(ackAfter) ?? false)) {
        newestAcked = c;
      }
    }
  }
  final paused = newestAcked?.type == onCommand;
  final waiting = newest != null &&
      (newest.status == 'pending' || newest.status == 'delivered');
  return DeviceInternetControlState(
    paused: paused,
    waiting: waiting,
    pendingCommand: waiting ? newest.type : null,
  );
}

/// U60 (#650, 7119037302): shared 48 dp tonal button for device card actions.
Widget _deviceTonalButton({
  Key? key,
  required VoidCallback? onPressed,
  required IconData icon,
  required String label,
}) {
  return FilledButton.tonalIcon(
    key: key,
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.sm, vertical: AppSpace.sm),
      alignment: AlignmentDirectional.centerStart,
      tapTargetSize: MaterialTapTargetSize.padded,
    ),
    icon: Icon(icon, size: 18),
    label: Text(label, softWrap: true),
  );
}

/// U60 (#650, 7119037302): 2-column action grid for per-device controls, falling back to
/// 1 column on ultra-narrow viewports (`< 268 dp`) so 200% text scale never overflows.
class _DeviceActionGrid extends StatelessWidget {
  final List<Widget> children;
  const _DeviceActionGrid({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoCols = constraints.maxWidth >= 268;
        if (!twoCols) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: AppSpace.xs),
                children[i],
              ],
            ],
          );
        }
        return Column(
          key: const ValueKey('deviceActionGrid2Col'),
          children: [
            for (var i = 0; i < children.length; i += 2) ...[
              if (i > 0) const SizedBox(height: AppSpace.xs),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: children[i]),
                    const SizedBox(width: AppSpace.xs),
                    Expanded(
                      child: i + 1 < children.length
                          ? children[i + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// U59 + U60 + U61 (#650, #969, 7120730242): per-device action grid.
///
/// While a pause/resume command is waiting on the handset, the busy control spans the full
/// row of the grid (B6, 7120730242) so "Pausing…" / "Resuming…" / «جارٍ إيقاف الجهاز…» never
/// orphan their ellipsis on a separate line and the waiting state stands out clearly.
class _DeviceActionsSection extends ConsumerWidget {
  final String childId;
  final Device device;
  final void Function(String command, {String? ringId}) onSend;
  final VoidCallback onOpenHistory;
  const _DeviceActionsSection({
    required this.childId,
    required this.device,
    required this.onSend,
    required this.onOpenHistory,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final history =
        ref.watch(deviceCommandHistoryProvider(device.id)).valueOrNull ??
            const <DeviceCommand>[];
    final internetState = resolveDeviceInternetControlState(history);

    bool offers(String command) => cardOffersCommand(device, command, history);

    final internetWidget = _buildInternetControl(context, internetState);
    final historyButton = _deviceTonalButton(
      key: ValueKey('deviceAction-history-${device.id}'),
      onPressed: onOpenHistory,
      icon: Icons.receipt_long,
      label: l10n.deliveryStatus,
    );

    final ringButton = _deviceTonalButton(
      key: ValueKey('deviceAction-ring-${device.id}'),
      onPressed: () => onSend('ring'),
      icon: Icons.notifications_active,
      label: l10n.ring,
    );
    final pairChildren = <Widget>[
      if (offers('stop_ring')) ...[
        ringButton,
        _deviceTonalButton(
          key: ValueKey('deviceAction-stopRing-${device.id}'),
          onPressed: () async {
            final ringId = await ringStopTarget(ref, device.id);
            if (!context.mounted) return;
            onSend('stop_ring', ringId: ringId);
          },
          icon: Icons.notifications_off_outlined,
          label: l10n.commandStopRing,
        ),
      ],
      if (offers('lock'))
        _deviceTonalButton(
          key: ValueKey('deviceAction-lock-${device.id}'),
          onPressed: () => onSend('lock'),
          icon: Icons.lock,
          label: l10n.lock,
        ),
      if (offers('unlock'))
        _deviceTonalButton(
          key: ValueKey('deviceAction-unlock-${device.id}'),
          onPressed: () => onSend('unlock'),
          icon: Icons.lock_open,
          label: l10n.unlock,
        ),
      // Without Stop ringing beside it, Ring comes here, so Lock and Unlock stay side by side.
      if (offers('ring') && !offers('stop_ring')) ringButton,
      // #1305 item 2: this handset's own internet, and the only internet control on this card.
      if (offers(internetState.activeCommand)) internetWidget,
      historyButton,
    ];

    return _DeviceActionGrid(children: pairChildren);
  }

  /// #1305 item 2: pauses or resumes the internet on this handset only, with the same
  /// server-confirmed rule as the device pause: the label flips only on an `acked` command,
  /// and a queued one says so instead of looking idle.
  Widget _buildInternetControl(
      BuildContext context, DeviceInternetControlState state) {
    final l10n = context.l10n;
    final command = state.activeCommand;
    // #1317 review (Codex): the waiting state keeps the internet wording and shows the pending
    // tooltip; the generic "Pausing device…" keys read like a whole-phone lock and would misname
    // an internet-only action.
    final label =
        state.paused ? l10n.commandResumeInternet : l10n.commandPauseInternet;
    final button = _deviceTonalButton(
      key: ValueKey('deviceAction-$command-${device.id}'),
      onPressed: state.waiting ? null : () => onSend(command),
      icon: state.paused ? Icons.wifi : Icons.wifi_off,
      label: label,
    );
    if (!state.waiting) return button;
    return Tooltip(
      key: ValueKey('internetControlPending-${state.pendingCommand}'),
      message: l10n.statusPending,
      child: button,
    );
  }
}

class _DeviceDeliverySummary extends ConsumerWidget {
  final Device device;
  const _DeviceDeliverySummary({required this.device});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(deviceCommandHistoryProvider(device.id));
    final style = Theme.of(context).textTheme.bodySmall;
    final l10n = context.l10n;
    return history.when(
      loading: () => Text(l10n.checkingCommandDelivery, style: style),
      error: (e, _) => Text(l10n.commandDeliveryUnavailable, style: style),
      data: (commands) {
        if (commands.isEmpty) return Text(l10n.noCommandsYet, style: style);
        final latest = commands.first;
        final reason = latest.refusalReason;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.latestCommand(
                l10n.commandType(latest.type),
                commandStatusText(l10n, latest),
                formatCommandTime(context, latest.createdAt),
              ),
              style: style,
            ),
            // Issue #231: a device-side refusal arrives as an ack, so this card is often the only
            // place the parent ever sees why the command did not take effect.
            if (reason != null)
              Text(
                commandRefusalText(
                  l10n, latest.type, device.effectiveName, reason,
                  devicePlatform: latest.deviceId == device.id ? device.platform : null,
                ),
                style:
                    style?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
          ],
        );
      },
    );
  }
}

/// Feature #10: grants one-off bonus minutes for today via
/// `POST /v1/controls/children/:id/bonus`; buttons disable while a grant
/// is in flight and the snackbar confirms the amount granted.
class _BonusTimeCard extends ConsumerStatefulWidget {
  final String childId;
  const _BonusTimeCard({required this.childId});

  @override
  ConsumerState<_BonusTimeCard> createState() => _BonusTimeCardState();
}

class _BonusTimeCardState extends ConsumerState<_BonusTimeCard> {
  bool _granting = false;

  Future<void> _grant(int minutes) async {
    final l10n = context.l10n;
    setState(() => _granting = true);
    try {
      await ref.read(apiClientProvider).raw.post(
        '/v1/controls/children/${widget.childId}/bonus',
        data: {'minutes': minutes},
      );
      ref.invalidate(rulesProvider(widget.childId));
      // Issue #475 follow-up: a bonus grant bumps rulesVersion (`controls.ts:88`), so the family
      // snapshot has to be refetched or the "not picked up yet" line can never appear after "+15 min".
      ref.invalidate(familyProvider);
      // #1305 item 27: also refresh each device's command history so the queued `bonus_time` row
      // appears and transitions to confirmed without waiting for a manual pull-to-refresh.
      final devices = ref.read(familyProvider).valueOrNull?.devicesFor(widget.childId) ?? const <Device>[];
      for (final device in devices) {
        ref.invalidate(deviceCommandHistoryProvider(device.id));
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.bonusGranted(minutes))),
        );
      }
    } on DioException catch (e) {
      // #441 review: the bonus route runs `requireConsent` too, so a 428 needs the sentence, not '$e'.
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.bonusFailed),
          onRetry: () => _grant(minutes),
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.bonusFailed),
          onRetry: () => _grant(minutes),
        );
      }
    } finally {
      if (mounted) setState(() => _granting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.bonusTime,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpace.xxs),
            Text(l10n.extraScreenTimeToday,
                style: Theme.of(context).textTheme.bodySmall),
            // Issue #475 follow-up: a grant bumps rulesVersion, so the card that grants it says whether
            // the phone has caught up yet. Renders nothing when it has, or when it never reported.
            RulesBehindBanner(childId: widget.childId),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.sm,
              children: [
                for (final minutes in const [15, 30, 60])
                  OutlinedButton(
                    onPressed: _granting ? null : () => _grant(minutes),
                    child: Text(ltrIsolate('+$minutes')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Feature #22: bedtime-style wind down. The OutlinedButton opens a 15/30 min
/// choice dialog; the chosen value POSTs `wind_down` for the child's devices
/// and a snackbar confirms the lock countdown.
class _WindDownCard extends ConsumerWidget {
  final String childId;
  const _WindDownCard({required this.childId});

  Future<void> _pickAndSend(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final minutes = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l10n.windDown),
        content: Text(l10n.windDownBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.cancel)),
          for (final m in const [15, 30])
            FilledButton.tonal(
                onPressed: () => Navigator.of(ctx).pop(m),
                child: Text(l10n.minutesShort(m))),
        ],
      ),
    );
    if (minutes == null || !context.mounted) return;
    try {
      await ref.read(apiClientProvider).raw.post(
        '/v1/controls/children/$childId/wind-down',
        data: {'minutes': minutes},
      );
      final devices = ref.read(familyProvider).valueOrNull?.devicesFor(childId) ?? const <Device>[];
      for (final device in devices) {
        ref.invalidate(deviceCommandHistoryProvider(device.id));
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.windDownConfirm(minutes))),
        );
      }
    } on DioException catch (e) {
      // #441 review: wind-down is a `controls.ts` write like the others.
      if (context.mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.windDownFailed),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.windDownFailed),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.windDown, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpace.xxs),
            Text(l10n.windDownSubtitle,
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              onPressed: () => _pickAndSend(context, ref),
              icon: const Icon(Icons.bedtime_outlined),
              label: Text(l10n.windDown),
            ),
          ],
        ),
      ),
    );
  }
}

/// POSTs a lock/unlock/ring command for [device] and refreshes its delivery
/// card. The snackbar says "queued", never "sent": the POST only creates a
/// pending row (`POST /v1/devices/:id/command` → `{status: "pending"}`).
///
/// Issue #221: the API now answers some commands with `{status: "failed",
/// reason}` instead of queueing them — a `locate_now` the phone's last
/// telemetry says it cannot answer. Reporting "queued" there would be the same
/// silent failure the refusal exists to remove, so the reason is shown instead.
Future<void> sendDeviceCommand(
  BuildContext context,
  WidgetRef ref,
  Device device,
  String command, {
  String? ringId,
}) async {
  // PA06 (#738): the same command tapped twice is one intent, so the second tap while the first POST is
  // still outstanding sends nothing. The guard is keyed by device and command, not device alone — a fast
  // lock then unlock is two intents and must reach the child as two.
  if (!beginCommandSend(device.id, command)) return;
  try {
    await _postCommand(context, ref, device, command, ringId: ringId);
  } finally {
    endCommandSend(device.id, command);
  }
}

Future<void> _postCommand(
  BuildContext context,
  WidgetRef ref,
  Device device,
  String command, {
  String? ringId,
}) async {
  final l10n = context.l10n;
  try {
    final response = await ref
        .read(apiClientProvider)
        .raw
        .post('/v1/devices/${device.id}/command', data: {
          'command': command,
          if (ringId != null) 'payload': {'ringId': ringId},
        });
    ref.invalidate(deviceCommandHistoryProvider(device.id));
    if (!context.mounted) return;
    final body = response.data;
    if (body is Map && body['status'] == 'failed') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content:
                Text(_refusalMessage(l10n, command, device, body['reason']))),
      );
      return;
    }
    // F1 (review 7039886009): no re-read here. A POST that queues the command answers `{status: "pending"}`
    // before the phone has even received it, so asking for `/latest` at that moment returns the same 404 or
    // the same older fix — a wasted request dressed up as a refresh. The fresh fix arrives when the phone
    // publishes its ping: the `location` message on `/v1/ws` calls `invalidateLocation` (`family_provider.dart`
    // `applyRealtimeMessage`), which is what a parent sees the tab update on.
    // #1293: the snackbar follows this command; it stops saying "not confirmed" once the phone acks.
    showCommandQueuedSnackBar(
      context,
      deviceId: device.id,
      responseBody: body,
      queuedText: l10n.commandQueued(l10n.commandType(command), device.effectiveName),
    );
  } on DioException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(commandErrorText(
            l10n, command, device.effectiveName, e, devicePlatform: device.platform,
          ))));
    }
  } catch (e) {
    if (context.mounted) {
      showErrorSnackBar(
        context,
        friendlyErrorText(l10n, e, () => l10n.commandFailed),
      );
    }
  }
}

/// Issue #231: both the immediate POST refusal and a later device-side refusal read the same
/// mapping, so the parent is never told two different things about one command.
String _refusalMessage(
        AppLocalizations l10n, String command, Device device, Object? reason) =>
    commandRefusalText(
      l10n, command, device.effectiveName, reason, devicePlatform: device.platform,
    );

class _AppsTab extends ConsumerWidget {
  final String childId;
  const _AppsTab({required this.childId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final rules = ref.watch(rulesProvider(childId));
    final overview = ref.watch(familyProvider).valueOrNull;
    final devices = overview?.devicesFor(childId) ?? const <Device>[];
    final childHasIphone = hasIphoneDevice(devices);
    final childHasAndroid = hasAndroidDevice(devices);
    final iphoneOnly = isIphoneOnlyChild(devices);
    // U40 (#953): headings exist only for a child who has both phones. With one platform the tab is
    // about one list, and a heading over the only list says nothing a parent cannot see.
    final mixedFamily = childHasAndroid && childHasIphone;
    final childName = overview?.children
            .where((c) => c.id == childId)
            .firstOrNull
            ?.displayName ??
        '';
    final groupDevices = [
      for (final d in devices)
        if (d.setup?.groups?.isNotEmpty ?? false) d,
    ];
    final canManagePerAppRules = childHasAndroid || !childHasIphone;
    // #456: the clock is a provider so a row can pin the sentence to a weekday morning.
    // #476: and it is read on the family's clock, where the child's phone enforces the window.
    final offset = overview?.family.utcOffsetMinutes;
    final now = familyWallClock(ref.watch(clockProvider)(), offset);
    // Karim 23 Nov: every app on the phone, with its icon and a one-tap switch, once the phone has
    // reported its apps. Until then the tab keeps the rule list it always had.
    final installed = canManagePerAppRules
        ? ref.watch(installedAppsProvider(childId)).valueOrNull
        : null;
    return rules.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorRetryView(
        message: friendlyErrorText(l10n, e, () => l10n.rulesLoadFailed),
        onRetry: () => ref.invalidate(rulesProvider(childId)),
      ),
      data: (ruleSet) {
        return ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              AppSpace.lg,
              AppSpace.sm,
              AppSpace.lg,
              AppSpace.lg + MediaQuery.paddingOf(context).bottom),
          children: [
            // F1 (UI/UX Bureau 7043461404, Arabic Bureau 7043544512): a mixed family always sees both headings, in
            // both states. Without the iPhone heading above the empty card, the card reads as being about all the
            // child's apps while an Android list with apps sits directly under it.
            if (mixedFamily)
              Padding(
                key: const ValueKey('appsTabIphoneHeading'),
                padding: const EdgeInsetsDirectional.fromSTEB(
                    0, AppSpace.sm, 0, AppSpace.xs),
                child: Text(l10n.appsTabIphoneHeading,
                    style: Theme.of(context).textTheme.titleMedium),
              ),
            if (groupDevices.isNotEmpty) ...[
              for (final d in groupDevices)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpace.sm),
                    child: AppGroupsSection(device: d),
                  ),
                ),
              const SizedBox(height: AppSpace.sm),
              if (iphoneOnly) ...[
                // #1046 (UI/UX Bureau 7120870405): keep the plain explanation visible beneath the
                // iPhone app groups so an iPhone-only child never reads as missing a per-app list.
                IphoneAppDetailsCard(
                  key: const ValueKey('appsTabIphoneSetupCard'),
                  childName: childName,
                  showNotYetNote: true,
                ),
                const SizedBox(height: AppSpace.sm),
              ],
            ] else if (childHasIphone) ...[
              // #1046 (UI/UX Bureau 7120870405): neutral iPhone empty-state card with phone_iphone
              // icon, surfaceContainer colour, "How it works" 3-step sheet (no PIN copy, U42),
              // and P-09 Fix 8 "Not yet available on iPhone" note.
              IphoneAppDetailsCard(
                key: const ValueKey('appsTabIphoneSetupCard'),
                childName: childName,
                showNotYetNote: true,
              ),
              const SizedBox(height: AppSpace.sm),
            ],
            if (mixedFamily && canManagePerAppRules)
              Padding(
                key: const ValueKey('appsTabAndroidHeading'),
                padding: const EdgeInsetsDirectional.fromSTEB(
                    0, AppSpace.sm, 0, AppSpace.xs),
                child: Text(l10n.appsTabAndroidHeading,
                    style: Theme.of(context).textTheme.titleMedium),
              ),
            if (canManagePerAppRules) ...[
              FilledButton.tonalIcon(
                key: const ValueKey('appsTabManageAppsButton'),
                onPressed: () => context.push('/child/$childId/rules?tab=apps'),
                icon: const Icon(Icons.block, size: 18),
                label: Text(l10n.editRules),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
            if (canManagePerAppRules &&
                installed != null &&
                installed.apps.isNotEmpty)
              ChildAppsList(
                key: const ValueKey('childAppsList'),
                childId: childId,
                ruleSet: ruleSet,
                report: installed,
                windowNote: (packageId) =>
                    _windowNote(context, packageId, ruleSet, now),
                onInsight: (packageId) =>
                    showAppInsightSheet(context, packageId),
              )
            else if (ruleSet.appRules.isEmpty && canManagePerAppRules)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
                child: Center(child: Text(l10n.noPerAppRules)),
              )
            else if (canManagePerAppRules && ruleSet.appRules.isNotEmpty)
              for (final r in ruleSet.appRules)
                ListTile(
                  leading: Icon(switch (r.action) {
                    'block' => Icons.block,
                    'time_limit' => Icons.timer_outlined,
                    _ => Icons.check_circle_outline,
                  }),
                  title: Text(r.appName),
                  // Karim 23 Nov: a parent reads the app's name, never its package id.
                  subtitle: _windowNote(context, r.packageId, ruleSet, now),
                  trailing: Text(r.action == 'time_limit'
                      ? (r.dailyLimitMinutes == null
                          ? '—'
                          : formatLimitDuration(l10n, r.dailyLimitMinutes!))
                      : switch (r.action) {
                          'block' => l10n.appActionBlock,
                          'allow' => l10n.appActionAllow,
                          _ => r.action,
                        }),
                  // Feature #12: tap a row for the curated insight sheet.
                  onTap: () => showAppInsightSheet(context, r.packageId),
                ),
          ],
        );
      },
    );
  }
}

/// #456: name the window that is overriding this app, so an "Allowed" row that the phone refuses
/// explains itself. Null when no bedtime, school or routine window is blocking it now.
Widget? _windowNote(
    BuildContext context, String packageId, RuleSet ruleSet, DateTime now) {
  final l10n = context.l10n;
  final window =
      activeWindowFor(packageId: packageId, rules: ruleSet, now: now);
  if (window == null) return null;
  return Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text(
      l10n.blockedNowBy(
        switch (window.kind) {
          WindowKind.school => l10n.schoolHours,
          WindowKind.bedtime => l10n.bedtime,
          WindowKind.routine => window.routineName ?? l10n.tabRoutines,
        },
        // Shown in the phone's clock, like the rule itself.
        displayTimeOnPhoneClock(context, parseTime(window.endsAt, TimeOfDay.fromDateTime(now))),
      ),
      key: ValueKey('blocked-now-$packageId'),
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.error),
    ),
  );
}

class _LocationTab extends ConsumerStatefulWidget {
  final String childId;
  const _LocationTab({required this.childId});

  @override
  ConsumerState<_LocationTab> createState() => _LocationTabState();
}

class _LocationTabState extends ConsumerState<_LocationTab> {
  int _followRequest = 0;

  @override
  Widget build(BuildContext context) {
    final childId = widget.childId;
    final l10n = context.l10n;
    final ping = ref.watch(locationProvider(childId));
    final childName = ref
            .watch(familyProvider)
            .valueOrNull
            ?.children
            .where((c) => c.id == childId)
            .firstOrNull
            ?.displayName ??
        '';
    // #869: the app could *show* a `locate_now` in a device's command history but had no way to send one, so
    // "Locate the child" had nothing behind it. It sits here, next to the state a parent reads when there is no
    // position, rather than in the device-command row — that row already wraps to three lines at 320 px and one
    // more button pushed an existing control out of the tapped area.
    //
    // F2 (review 7039886009): a child can have more than one phone. One unlabelled button wired to the first
    // device would leave every other device unreachable, and the parent could not tell which phone was asked,
    // so there is one button per device and each names its phone when there is more than one.
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final devices = [
      for (final d in ref.watch(familyProvider).valueOrNull?.devicesFor(childId) ??
          const <Device>[])
        resolveDeviceDisplayName(d, renameOverrides),
    ];
    final locate = devices.isEmpty
        ? null
        : Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              for (final d in devices)
                OutlinedButton.icon(
                  key: ValueKey('locateNow-${d.id}'),
                  onPressed: () {
                    // #1529: pressing "Locate now" re-enables follow so the map re-centres on the
                    // last fix immediately and follows the fresh fix when it arrives.
                    setState(() => _followRequest++);
                    sendDeviceCommand(context, ref, d, 'locate_now');
                  },
                  icon: const Icon(Icons.my_location, size: 18),
                  label: Text(devices.length == 1
                      ? l10n.commandLocateNow
                      : '${l10n.commandLocateNow} (${isolateDeviceLabel(d.effectiveName)})'),
                ),
            ],
          );
    return ping.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      // #850: never show exception text to a parent. A read refused for permission says so; anything
      // else is the plain localized line, with no error detail.
      error: (e, _) => ErrorRetryView(
        message: friendlyErrorText(l10n, e, () => l10n.locationLoadFailed),
        onRetry: () => ref.invalidate(locationProvider(childId)),
      ),
      data: (p) => ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            AppSpace.lg,
            AppSpace.lg,
            AppSpace.lg,
            AppSpace.lg + MediaQuery.paddingOf(context).bottom),
        children: [
          if (locate != null) ...[
            Align(alignment: AlignmentDirectional.centerStart, child: locate),
            const SizedBox(height: AppSpace.sm),
          ],
          if (p == null)
            Text(l10n.noLocationReported)
          else ...[
            // Karim 22 Nov: a real map, a place name and freshness, never raw coordinates.
            ChildLocationCard(
              ping: p,
              childName: childName,
              devices: devices,
              followRequest: _followRequest,
            ),
            const SizedBox(height: AppSpace.md),
          ],
          // Feature #15: today's location history with a time scrubber.
          _HistoryScrubber(childId: childId),
          const SizedBox(height: AppSpace.md),
        ],
      ),
    );
  }
}

/// Feature #15: slider + ◀/▶ steppers scrubbing through today's location
/// history. The steppers jump 15 minutes along the timeline, selecting the
/// nearest ping to the target time.
class _HistoryScrubber extends ConsumerStatefulWidget {
  final String childId;
  const _HistoryScrubber({required this.childId});

  @override
  ConsumerState<_HistoryScrubber> createState() => _HistoryScrubberState();
}

class _HistoryScrubberState extends ConsumerState<_HistoryScrubber> {
  int _index = 0;

  static int _nearestIndex(List<LocationPing> pings, DateTime target) {
    var best = 0;
    var bestDiff = const Duration(days: 365);
    for (var i = 0; i < pings.length; i++) {
      final ts = pings[i].timestamp;
      if (ts == null) continue;
      final diff = ts.difference(target).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        best = i;
      }
    }
    return best;
  }

  void _step(List<LocationPing> pings, int direction) {
    final current = pings[_index.clamp(0, pings.length - 1)].timestamp;
    if (current == null) return;
    setState(() => _index =
        _nearestIndex(pings, current.add(Duration(minutes: 15 * direction))));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final history = ref.watch(locationHistoryProvider(widget.childId));
    return history.when(
      loading: () => const Card(
          child: Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Center(child: CircularProgressIndicator()))),
      error: (e, _) => Card(
          child: ListTile(
        leading: const Icon(Icons.history),
        title: Text(
            friendlyErrorText(l10n, e, () => l10n.locationHistoryLoadFailed)),
        trailing: TextButton(
          onPressed: () =>
              ref.invalidate(locationHistoryProvider(widget.childId)),
          child: Text(l10n.retry),
        ),
      )),
      data: (pings) {
        if (pings.isEmpty) {
          return Card(
              child: ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(l10n.noLocationHistoryToday)));
        }
        final ping = pings[_index.clamp(0, pings.length - 1)];
        final ts = ping.timestamp;
        return Card(
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
                AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.todaysRoute,
                    style: Theme.of(context).textTheme.titleMedium),
                Slider(
                  value: _index.clamp(0, pings.length - 1).toDouble(),
                  min: 0,
                  max: (pings.length - 1).toDouble(),
                  divisions: pings.length > 1 ? pings.length - 1 : null,
                  onChanged: (v) => setState(() => _index = v.round()),
                ),
                Row(
                  children: [
                    IconButton(
                      tooltip: l10n.back15Tooltip,
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () => _step(pings, -1),
                    ),
                    IconButton(
                      tooltip: l10n.forward15Tooltip,
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () => _step(pings, 1),
                    ),
                    const SizedBox(width: AppSpace.xs),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          PlaceNameText(
                              ping: ping,
                              style: Theme.of(context).textTheme.bodyMedium,
                              maxLines: 1),
                          Text(
                            ts == null
                                ? l10n.accuracyUnknown
                                : '${phoneClockLabel(context, ts)} · '
                                    '${l10n.accuracyShort(ping.accuracyM.round())}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AlertsTab extends ConsumerStatefulWidget {
  final String childId;
  const _AlertsTab({required this.childId});

  @override
  ConsumerState<_AlertsTab> createState() => _AlertsTabState();
}

class _AlertsTabState extends ConsumerState<_AlertsTab> {
  final List<Alert> _olderItems = [];
  final Map<String, ProviderSubscription<AsyncValue<AlertLookupResult>>>
      _olderDetailSubscriptions = {};
  int _loadedPage = 1;
  int? _latestTotal;
  bool _loadingMore = false;
  bool _exhausted = false;
  String? _loadMoreError;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _refreshIfAlreadyCached(widget.childId);
  }

  @override
  void dispose() {
    _closeOlderDetailSubscriptions();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AlertsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childId != widget.childId) {
      _resetPagination();
      _refreshIfAlreadyCached(widget.childId);
    }
  }

  void _closeOlderDetailSubscriptions() {
    for (final sub in _olderDetailSubscriptions.values) {
      sub.close();
    }
    _olderDetailSubscriptions.clear();
  }

  void _resetPagination() {
    _closeOlderDetailSubscriptions();
    _olderItems.clear();
    _loadedPage = 1;
    _latestTotal = null;
    _loadingMore = false;
    _exhausted = false;
    _loadMoreError = null;
    _loadGeneration++;
  }

  /// #1801: `alertsProvider` is non-autoDispose, so reopening a child's Alerts
  /// tab later in the day would otherwise render an hours-old cached page.
  /// Refresh automatically when a prior snapshot is already cached while
  /// keeping cold mounts to a single fetch.
  void _refreshIfAlreadyCached(String childId) {
    final provider = alertsProvider(AlertFilter(childId: childId));
    if (!ref.exists(provider)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(provider);
    });
  }

  /// [attemptCount] is the version that was reviewed. A row that has grown since stays to review.
  void _markOlderItemAcknowledged(String alertId, int attemptCount) {
    final idx = _olderItems.indexWhere((item) => item.id == alertId);
    if (idx < 0 || _olderItems[idx].attemptCount > attemptCount) return;
    _olderDetailSubscriptions.remove(alertId)?.close();
    if (_olderItems[idx].acknowledged) return;
    if (!mounted) return;
    setState(() {
      _olderItems[idx] = _olderItems[idx].copyWith(acknowledged: true);
    });
  }

  void _watchOlderDetailReconciliation(String alertId) {
    final idx = _olderItems.indexWhere((item) => item.id == alertId);
    if (idx < 0 || _olderItems[idx].acknowledged) return;
    final current = ref.read(alertByIdProvider(alertId)).asData?.value.alert;
    if (current != null && current.acknowledged) {
      _markOlderItemAcknowledged(alertId, current.attemptCount);
      return;
    }
    if (_olderDetailSubscriptions.containsKey(alertId)) return;
    _olderDetailSubscriptions[alertId] =
        ref.listenManual<AsyncValue<AlertLookupResult>>(
      alertByIdProvider(alertId),
      (previous, next) {
        final alert = next.asData?.value.alert;
        if (alert != null && alert.acknowledged) {
          _markOlderItemAcknowledged(alertId, alert.attemptCount);
        }
      },
    );
  }

  Future<void> _loadOlderAlerts(AlertFilter filter) async {
    if (_loadingMore || _exhausted) return;
    final generation = _loadGeneration;
    final targetChildId = widget.childId;
    final nextPage = _loadedPage + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final res = await ref.read(apiClientProvider).raw.get(
        '/v1/alerts',
        queryParameters: {'page': nextPage, 'limit': 50, ...filter.toQuery()},
      );
      if (!mounted ||
          generation != _loadGeneration ||
          widget.childId != targetChildId) {
        return;
      }
      final nextData = AlertsPage.fromJson(res.data);
      final matching = [
        for (final a in nextData.items)
          if (a.childId.isEmpty || a.childId == targetChildId) a,
      ];
      setState(() {
        _loadedPage = nextPage;
        _latestTotal = nextData.total;
        if (nextData.items.isEmpty) {
          _exhausted = true;
        } else {
          for (final a in matching) {
            final idx = _olderItems.indexWhere((item) => item.id == a.id);
            if (idx < 0) {
              _olderItems.add(a);
            } else if (a.isNewerThan(_olderItems[idx])) {
              _olderItems[idx] = a;
            }
          }
        }
      });
    } on DioException catch (e) {
      if (!mounted ||
          generation != _loadGeneration ||
          widget.childId != targetChildId) {
        return;
      }
      setState(() {
        _loadMoreError = friendlyErrorText(
          context.l10n,
          e,
          () => context.l10n.alertsLoadFailed,
        );
      });
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loadingMore = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final filter = AlertFilter(childId: widget.childId);
    final alerts = ref.watch(alertsProvider(filter));
    ref.listen<({String alertId, int attemptCount, int seq})?>(
      lastAcknowledgedAlertProvider,
      (_, next) {
        if (next != null) {
          _markOlderItemAcknowledged(next.alertId, next.attemptCount);
        }
      },
    );
    return alerts.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorRetryView(
        message: friendlyErrorText(l10n, e, () => l10n.alertsLoadFailed),
        onRetry: () => ref.invalidate(alertsProvider(filter)),
      ),
      data: (page) {
        Future<void> refreshAlerts() async {
          setState(_resetPagination);
          ref.invalidate(alertsProvider(filter));
          await ref.read(alertsProvider(filter).future);
        }

        if (page.items.isEmpty) {
          return RefreshIndicator(
            onRefresh: refreshAlerts,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 120),
                  child: Center(child: Text(l10n.noRecentAlerts)),
                ),
              ],
            ),
          );
        }
        final mergedById = <String, Alert>{};
        for (final a in page.items) {
          if (a.childId.isEmpty || a.childId == widget.childId) {
            mergedById[a.id] = a;
          }
        }
        for (final a in _olderItems) {
          if (a.childId.isEmpty || a.childId == widget.childId) {
            final onFirstPage = mergedById[a.id];
            if (onFirstPage == null || a.isNewerThan(onFirstPage)) {
              mergedById[a.id] = a;
            }
          }
        }
        final items = mergedById.values.toList()
          ..sort((a, b) {
            final aPinned =
                isParentDecisionAlert(a) && isPendingParentRequest(a);
            final bPinned =
                isParentDecisionAlert(b) && isPendingParentRequest(b);
            if (aPinned != bPinned) return aPinned ? -1 : 1;
            final aTime = a.effectiveTimestamp;
            final bTime = b.effectiveTimestamp;
            if (aTime == null && bTime == null) return b.id.compareTo(a.id);
            if (aTime == null) return 1;
            if (bTime == null) return -1;
            final byTime = bTime.compareTo(aTime);
            return byTime != 0 ? byTime : b.id.compareTo(a.id);
          });
        final effectiveTotal =
            _loadedPage > 1 && _latestTotal != null ? _latestTotal! : page.total;
        final hasMore =
            !_exhausted && page.items.isNotEmpty && items.length < effectiveTotal;
        return RefreshIndicator(
          onRefresh: refreshAlerts,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              for (final a in items)
                AlertTile(
                  alert: a,
                  onTap: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            AlertDetailScreen(alertId: a.id, initialAlert: a),
                      ),
                    );
                    if (!mounted) return;
                    _watchOlderDetailReconciliation(a.id);
                  },
                  onAck: () async {
                    await acknowledgeAlertOnServer(
                      ProviderScope.containerOf(context, listen: false),
                      a,
                    );
                    _markOlderItemAcknowledged(a.id, a.attemptCount);
                  },
                ),
              if (_loadingMore)
                const Padding(
                  padding: EdgeInsets.all(AppSpace.lg),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_loadMoreError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.md,
                    vertical: AppSpace.sm,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _loadMoreError!,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      TextButton(
                        key: const ValueKey('child-alerts-load-more'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: () => _loadOlderAlerts(filter),
                        child: Text(
                          l10n.loadMore,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                )
              else if (hasMore)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.md,
                    vertical: AppSpace.sm,
                  ),
                  child: Center(
                    child: TextButton(
                      key: const ValueKey('child-alerts-load-more'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () => _loadOlderAlerts(filter),
                      child: Text(
                        l10n.loadMore,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Opens the Feature #12 insight bottom sheet for [packageId]: age rating,
/// risk chips and kid-friendly alternatives. Unknown apps (404 from the
/// curated DB) get a 'No insights' placeholder.
Future<void> showAppInsightSheet(BuildContext context, String packageId) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: _AppInsightSheet(packageId: packageId),
    ),
  );
}

class _AppInsightSheet extends ConsumerWidget {
  final String packageId;
  const _AppInsightSheet({required this.packageId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final insight = ref.watch(appInsightsProvider(packageId));
    return insight.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(AppSpace.xxl),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: ErrorRetryView(
          message: friendlyErrorText(l10n, e, () => l10n.insightsLoadFailed),
          onRetry: () => ref.invalidate(appInsightsProvider(packageId)),
        ),
      ),
      data: (data) {
        if (data == null) {
          return Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Text(l10n.noInsightsYet),
          );
        }
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsetsDirectional.fromSTEB(
              AppSpace.xl, 0, AppSpace.xl, AppSpace.xl),
          children: [
            Text(data.appName.isEmpty ? packageId : data.appName,
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpace.xs),
            Text(l10n.ageRating(data.ageRating.isEmpty ? '—' : data.ageRating)),
            if (data.risks.isNotEmpty) ...[
              const SizedBox(height: AppSpace.md),
              Text(l10n.risks, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: AppSpace.xs),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  for (final r in data.risks)
                    WholeNameChip(r)
                ],
              ),
            ],
            if (data.alternatives.isNotEmpty) ...[
              const SizedBox(height: AppSpace.md),
              Text(l10n.saferAlternatives,
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: AppSpace.xs),
              for (final a in data.alternatives)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
                  child: Row(children: [
                    const Icon(Icons.swap_horiz, size: 16),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(child: Text(a))
                  ]),
                ),
            ],
          ],
        );
      },
    );
  }
}

/// Shared alert list tile with severity coloring. Severity is its own semantic
/// role ([AppTokens.severityCritical] and friends) because the alert-dot
/// palette is pinned by the alert-screen test and is not the body-text
/// danger/warn/ok palette.
class AlertTile extends ConsumerWidget {
  final Alert alert;
  final VoidCallback? onTap;
  final FutureOr<void> Function()? onAck;
  final AccessRequestResolved? onRequestResolved;
  final ValueChanged<Alert>? onTimeRequestResolved;

  /// #1029: count of additional flagged messages that arrived after the parent last opened this alert.
  final int newSinceCount;
  const AlertTile({
    super.key,
    required this.alert,
    this.onTap,
    this.onAck,
    this.onRequestResolved,
    this.onTimeRequestResolved,
    this.newSinceCount = 0,
  });

  static Color severityColor(String severity, [BuildContext? context]) =>
      (context?.tokens ?? AppTokens.light).severityDot(severity);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final isAppBlocked = alert.category == 'app_blocked';
    final isTimeRequest = alert.requestedScreenTimeMinutes != null;
    final isInstallRequest = alert.category == 'install_request';
    final overview = isAppBlocked || isInstallRequest
        ? ref.watch(familyProvider).valueOrNull
        : null;
    final child =
        overview?.children.where((c) => c.id == alert.childId).firstOrNull;
    final installed = isAppBlocked && !isTimeRequest
        ? alertInstalledAppsReport(
            ref.watch(installedAppsByDeviceProvider(alert.childId)).valueOrNull,
            alert.deviceId,
          )
        : null;
    final identity = resolveAppAlertIdentity(alert, installed,
        fallbackName: l10n.unknownApp);

    final String titleText;
    final contactName = alert.socialContactName;
    final socialContactLine = isSocialAlertCategory(alert.category)
        ? (alert.isContentSocialAlert
            ? (contactName == null ? null : firstStrongIsolate(contactName))
            // #1735: this row has only the alert; "From" is said only when the alert says the line was received.
            : socialContactHeaderLine(
                l10n,
                alertFlaggedDirection(alert),
                contactName == null
                    ? l10n.socialAlertUnknownContact
                    : firstStrongIsolate(contactName)))
        : null;
    final String? socialLatestLine;
    final blockedAttemptLine = blockedAttemptCountLine(context, alert);
    final String? genericSubtitleText;
    // #2519: show the canonical blocked site under the title on the Alerts list only when the parent
    // has a visible site name (never when withheld or deleted).
    final webThreatSiteLine =
        alert.category == 'web_threat' ? visibleBlockedSiteForTile(alert) : null;
    if (alert.hasSocialCountSummary) {
      final appKey =
          alert.metadata['app']?.toString().trim().toLowerCase() ?? '';
      final isSecondCopy = alert.metadata['secondCopy'] == true;
      final appLabel = ltrIsolate(socialAppLabel(appKey, l10n, isSecondCopy));
      titleText = l10n.socialAlertCountTitleFor(
        alert,
        count: alert.socialMessageCount,
        appLabel: appLabel,
      );
      final latestAt = alert.effectiveTimestamp;
      final latestClock = latestAt == null
          ? ''
          : phoneClockLabel(context, latestAt);
      socialLatestLine = latestClock.isEmpty
          ? null
          : l10n.socialAlertLatestAtFor(alert, latestClock);
      genericSubtitleText = null;
    } else {
      final when = alert.createdAt == null
          ? ''
          : isTimeRequest
              ? formatTimeRequestTimestamp(
                  context,
                  alert.createdAt!,
                  now: ref.watch(clockProvider)(),
                  forceDate: alert.timeRequestExpired,
                )
              : phoneDayAndClock(
                  context,
                  alert.createdAt!,
                  day: DateFormat.MMMd(context.localeName),
                );
      final isChildDeleted = alert.category == 'child_deleted';
      titleText = isAppBlocked
          ? appAlertTitle(
              alert: alert,
              l10n: l10n,
              childName: child?.displayName ?? l10n.childFallback,
              identity: identity,
            )
          : isChildDeleted
              ? formatChildDeletedAlertTitle(
                  alert,
                  l10n,
                  isEnglish: context.localeName.startsWith('en'),
                )
              : l10n.alertTitleFor(
                  alert.category,
                  alert.title,
                  isEnglish: context.localeName.startsWith('en'),
                  tamperType: alert.metadata['type']?.toString(),
                  childName: child?.displayName ??
                      (alert.metadata['bodyParams'] as Map?)?['childName']
                          ?.toString(),
                );
      socialLatestLine = null;
      // The title of a newly installed app does not name it, so the second line says which app and whose phone.
      final installedApp = isInstallRequest
          ? ((alert.metadata['bodyParams'] as Map?)?['app'] ??
                  alert.metadata['appName'])
              ?.toString()
              .trim()
          : null;
      final category = isTimeRequest
          ? l10n.alertCategoryScreenTime
          : isInstallRequest
              ? [
                  if (installedApp != null && installedApp.isNotEmpty)
                    firstStrongIsolate(installedApp),
                  firstStrongIsolate(child?.displayName ?? l10n.childFallback),
                ].join(' · ')
              : l10n.alertCategory(alert.category);
      final detail = switch (alert.category) {
        'ring' => alertBodyFor(alert, l10n),
        suggestiveSiteCategory =>
          formatSuggestiveSiteBody(alert, l10n, childName: child?.displayName),
        _ => '',
      };
      genericSubtitleText = detail.isEmpty
          ? (isTimeRequest && when.isEmpty ? category : '$category · $when')
          : (when.isEmpty ? detail : '$detail · $when');
    }

    final Widget? newBadge = newSinceCount > 0
        ? Container(
            key: ValueKey('alert-new-since-${alert.id}'),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm, vertical: 2),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Text(
              l10n.socialAlertNewSince(newSinceCount),
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        : null;

    final mutedStyle =
        theme.textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant);
    final Widget subtitleContent;
    if (socialContactLine != null ||
        socialLatestLine != null ||
        webThreatSiteLine != null ||
        blockedAttemptLine != null ||
        newBadge != null) {
      subtitleContent = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (webThreatSiteLine != null)
            Text(
              webThreatSiteLine,
              key: ValueKey('alert-blocked-site-${alert.id}'),
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          if (socialContactLine != null)
            Row(
              children: [
                Flexible(
                  child: Text(
                    socialContactLine,
                    key: ValueKey('alert-contact-${alert.id}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: mutedStyle,
                  ),
                ),
                if (!alert.isContentSocialAlert && alert.contactUncertain)
                  const ChatIdentityUncertaintyMarker(),
              ],
            ),
          if (genericSubtitleText != null) Text(genericSubtitleText),
          if (socialLatestLine != null)
            Text(
              socialLatestLine,
              key: ValueKey('alert-latest-${alert.id}'),
              style: mutedStyle,
            ),
          if (blockedAttemptLine != null)
            Text(
              blockedAttemptLine,
              key: ValueKey('alert-attempt-count-${alert.id}'),
              style: mutedStyle,
            ),
          if (newBadge != null) ...[
            const SizedBox(height: AppSpace.xs),
            newBadge,
          ],
        ],
      );
    } else {
      subtitleContent = Text(
        genericSubtitleText ?? '',
        maxLines: alert.category == 'ring' ? 2 : null,
      );
    }

    // On a narrow phone with large text a picture beside the title leaves too little room for whole
    // words, so it goes above the title.
    final tight = isTightForWords(context);
    final Widget picture = isAppBlocked
        ? AppAlertLeading(alert: alert, identity: identity)
        : alert.category == 'child_deleted'
            ? Icon(
                Icons.person_remove,
                key: ValueKey('alert-child-deleted-icon-${alert.id}'),
                color: severityColor(alert.severity, context),
              )
            : Icon(Icons.circle, color: severityColor(alert.severity, context), size: 14);
    return Card(
      key: ValueKey('alert-card-${alert.id}'),
      child: InkWell(
        onTap: onTap,
        // The tile below carries the name and the action; a screen reader should not meet a second,
        // nameless area.
        excludeFromSemantics: true,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: tight ? null : picture,
              // Whole in every language and text size: the end of the sentence often carries the point.
              title: tight
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        picture,
                        const SizedBox(height: AppSpace.sm),
                        Text(titleText),
                      ],
                    )
                  : Text(titleText),
              subtitle: subtitleContent,
              onTap: onTap,
            ),
            if (onAck != null && !isParentDecisionAlert(alert))
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg,
                  0,
                  AppSpace.lg,
                  AppSpace.md,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: AlertAcknowledgeButton(
                    buttonKey: ValueKey('alert-ack-${alert.id}'),
                    alert: alert,
                    onAckOverride: onAck,
                  ),
                ),
              ),
            if (suggestiveSiteDomain(alert) != null)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg,
                  0,
                  AppSpace.lg,
                  AppSpace.md,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SuggestiveSiteAction(
                    key: ValueKey(alert.id),
                    alert: alert,
                  ),
                ),
              ),
            if (isAccessRequestAlert(alert))
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg,
                  0,
                  AppSpace.lg,
                  AppSpace.lg,
                ),
                child: AccessRequestActions(
                  alert: alert,
                  identity: identity,
                  onResolved: onRequestResolved,
                ),
              ),
            if ((timeRequestActionsEnabled || alert.timeRequestExpired) &&
                isTimeRequest)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg,
                  0,
                  AppSpace.lg,
                  AppSpace.lg,
                ),
                child: TimeRequestActions(
                  key: ValueKey(alert.id),
                  alert: alert,
                  onResolved: onTimeRequestResolved,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// #2519: visible blocked site name for [AlertTile], or null when withheld, deleted, or absent.
String? visibleBlockedSiteForTile(Alert alert) {
  if (alert.metadata['siteNameDeleted'] == true ||
      alert.metadata[siteNameWithheldKey] == true) {
    return null;
  }
  final site = [alert.metadata['domain'], alert.metadata['host']]
      .map((value) => value?.toString().trim() ?? '')
      .firstWhere((value) => value.isNotEmpty, orElse: () => '');
  return site.isEmpty ? null : ltrIsolateHost(site);
}

/// Resolves the inline error sentence for `DELETE /v1/devices/:id` (#742).
String removeDeviceErrorText(AppLocalizations l10n, Object error) {
  if (error is DioException) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    final code = data is Map ? data['error'] : null;
    if (code == 'mfa_reenroll_required') return l10n.authenticatorNeeded;
    if (status == 401 || code == 'reauth_failed') {
      return l10n.deleteChildWrongProof;
    }
    if (status == 429) {
      return l10n.deleteChildRateLimited;
    }
    // The server answered, so the connection works and is not what the parent should check.
    if (status != null) {
      return friendlyErrorText(
        l10n,
        error,
        () => status >= 500 ? l10n.errorServerUnavailable : l10n.errorSomethingWentWrong,
      );
    }
  }
  return friendlyErrorText(l10n, error, () => l10n.removeDeviceFailed);
}

/// #1446 (UI/UX Bureau 7415319383): below 360 dp wide, or at 2x+ text scale,
/// open the remove-device re-authentication confirmation as a full-screen page
/// so the title never breaks mid-word and both proof inputs plus Submit stay
/// reachable inside one scroll view with the keyboard up.
bool shouldUseFullScreenRemoveDevice(Size size, TextScaler textScaler) =>
    size.width < 360 || textScaler.scale(1.0) >= 2.0;

/// #1574: opens the Rename device bottom sheet, updates the device card at once,
/// and shows a 4 s Undo snackbar on success or rolls back on failure.
Future<void> _renameDevice(
    BuildContext context, WidgetRef ref, Device device) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.of(context);
  final api = ref.read(apiClientProvider).raw;
  final overridesNotifier = ref.read(deviceDisplayNameOverridesProvider.notifier);

  final result = await showRenameDeviceSheet(context, device: device);
  if (result == null) return;

  final previousDisplayName = device.displayName;
  final nextDisplayName = result.displayName;
  final hadPreviousOverride =
      overridesNotifier.state.containsKey(device.id);
  final previousOverrideValue = overridesNotifier.state[device.id];

  void setOverride(String? value) {
    overridesNotifier.state = {
      ...overridesNotifier.state,
      device.id: value,
    };
  }

  void restoreOverride() {
    final next = Map<String, String?>.from(overridesNotifier.state);
    if (hadPreviousOverride) {
      next[device.id] = previousOverrideValue;
    } else {
      next.remove(device.id);
    }
    overridesNotifier.state = next;
  }

  setOverride(nextDisplayName);
  try {
    await api.patch(
      '/v1/devices/${device.id}',
      data: {'displayName': nextDisplayName},
    );
    ref.invalidate(familyProvider);
    if (!context.mounted) return;
    // #1714: times out after the undo window and leaves with this screen (it used to stay until
    // dismissed and follow the parent to Home).
    showUndoSnackBar(
      messenger,
      duration: kRenameDeviceUndoWindow,
      message: l10n.renameDeviceSuccess,
      undoLabel: l10n.undo,
      onUndo: () {
        setOverride(previousDisplayName);
        unawaited(() async {
          try {
            await api.patch(
              '/v1/devices/${device.id}',
              data: {'displayName': previousDisplayName},
            );
            ref.invalidate(familyProvider);
          } catch (e) {
            setOverride(nextDisplayName);
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  friendlyErrorText(l10n, e, () => l10n.renameDeviceFailed),
                ),
              ),
            );
          }
        }());
      },
    );
  } catch (e) {
    restoreOverride();
    if (context.mounted) {
      showErrorSnackBar(
        context,
        friendlyErrorText(l10n, e, () => l10n.renameDeviceFailed),
      );
    }
  }
}

Future<void> _confirmRemoveDevice(
    BuildContext context, WidgetRef ref, Device device) async {
  final l10n = context.l10n;
  final isolatedModel = firstStrongIsolate(device.effectiveName);
  final mq = MediaQuery.of(context);
  final fullScreen = shouldUseFullScreenRemoveDevice(mq.size, mq.textScaler);
  final removed = fullScreen
      ? await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => _RemoveDeviceDialog(
              device: device,
              isolatedModel: isolatedModel,
              fullScreen: true,
            ),
          ),
        )
      : await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _RemoveDeviceDialog(
            device: device,
            isolatedModel: isolatedModel,
            fullScreen: false,
          ),
        );
  if (removed != true || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(l10n.removeDeviceSuccess(isolatedModel))),
  );
}

enum _RemoveDeviceProofField { password, code }

/// #742 / #1446: Re-authentication confirmation before `DELETE /v1/devices/:id`.
///
/// Mirrors `#1385` (`RemoveChildScreen`): asks for the parent's password (and 6-digit
/// authenticator code when MFA is enabled), surfaces inline errors right under the
/// failing proof field while keeping focus on that field, and switches to a full-screen
/// scrollable page at compact widths (<360 dp) or large text scales (>=2.0x).
class _RemoveDeviceDialog extends ConsumerStatefulWidget {
  final Device device;
  final String isolatedModel;
  final bool fullScreen;

  const _RemoveDeviceDialog({
    required this.device,
    required this.isolatedModel,
    this.fullScreen = false,
  });

  @override
  ConsumerState<_RemoveDeviceDialog> createState() => _RemoveDeviceDialogState();
}

class _RemoveDeviceDialogState extends ConsumerState<_RemoveDeviceDialog> {
  final _passwordController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordFocus = FocusNode();
  final _codeFocus = FocusNode();
  final _passwordFieldKey = GlobalKey();
  final _codeFieldKey = GlobalKey();
  bool _saving = false;
  String? _error;

  /// The server said there is no authenticator, although the status had not told us.
  bool _reenroll = false;
  _RemoveDeviceProofField _lastActiveField = _RemoveDeviceProofField.password;
  _RemoveDeviceProofField _errorField = _RemoveDeviceProofField.password;

  @override
  void initState() {
    super.initState();
    _passwordFocus.addListener(() {
      if (_passwordFocus.hasFocus) {
        _lastActiveField = _RemoveDeviceProofField.password;
        _ensureKeyVisible(_passwordFieldKey);
      }
    });
    _codeFocus.addListener(() {
      if (_codeFocus.hasFocus) {
        _lastActiveField = _RemoveDeviceProofField.code;
        _ensureKeyVisible(_codeFieldKey);
      }
    });
  }

  @override
  void dispose() {
    _passwordFocus.dispose();
    _codeFocus.dispose();
    _passwordController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _ensureKeyVisible(GlobalKey key, {double alignment = 0.0}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = key.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: alignment,
          duration: const Duration(milliseconds: 150),
        );
      }
    });
  }

  Future<void> _submit({required bool mfaEnabled}) async {
    if (_saving || _passwordController.text.isEmpty) return;
    final l10n = context.l10n;
    final targetField =
        mfaEnabled && _lastActiveField == _RemoveDeviceProofField.code
            ? _RemoveDeviceProofField.code
            : _RemoveDeviceProofField.password;
    setState(() {
      _saving = true;
      _error = null;
      _errorField = targetField;
    });
    try {
      final code = normalizeDigits(_codeController.text.trim());
      await ref.read(apiClientProvider).raw.delete(
        '/v1/devices/${widget.device.id}',
        data: {
          'password': _passwordController.text,
          if (mfaEnabled && code.isNotEmpty) 'mfaCode': code,
        },
      );
      ref.invalidate(familyProvider);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      logParentError(e);
      if (isMfaReenrollRequired(e)) {
        _passwordController.clear();
        _codeController.clear();
        setState(() {
          _saving = false;
          _reenroll = true;
        });
        return;
      }
      setState(() {
        _saving = false;
        _error = removeDeviceErrorText(l10n, e);
        _errorField = targetField;
      });
      final focusNode = targetField == _RemoveDeviceProofField.code
          ? _codeFocus
          : _passwordFocus;
      final fieldKey = targetField == _RemoveDeviceProofField.code
          ? _codeFieldKey
          : _passwordFieldKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        focusNode.requestFocus();
        // Run after EditableText's focus showOnScreen so the failing field + its inline
        // error always win and stay top-aligned in the visible viewport above the keyboard.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final ctx = fieldKey.currentContext;
          if (ctx != null) {
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.0,
              duration: const Duration(milliseconds: 150),
            );
          }
        });
      });
    }
  }

  Widget _inlineError(ThemeData theme) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.xs),
        child: Text(
          _error!,
          key: const ValueKey('removeDeviceError'),
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error),
        ),
      );

  Widget _buildFields(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    bool mfaEnabled,
    bool noAuthenticator,
  ) {
    if (noAuthenticator) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.removeDeviceConfirmBody),
          const SizedBox(height: AppSpace.md),
          const AuthenticatorNeededText(),
        ],
      );
    }
    final showPasswordError =
        _error != null && (!mfaEnabled || _errorField == _RemoveDeviceProofField.password);
    final showCodeError =
        _error != null && mfaEnabled && _errorField == _RemoveDeviceProofField.code;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.removeDeviceConfirmBody),
        const SizedBox(height: AppSpace.md),
        Container(
          key: _passwordFieldKey,
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FittingLabel(
                label: l10n.accountPasswordLabel,
                alwaysAbove: !widget.fullScreen,
                builder: (context, labelInField) => TextField(
                  key: const ValueKey('removeDevicePasswordField'),
                  controller: _passwordController,
                  focusNode: _passwordFocus,
                  readOnly: _saving,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  scrollPadding: const EdgeInsets.only(bottom: 48),
                  textInputAction: mfaEnabled ? TextInputAction.next : TextInputAction.done,
                  onSubmitted: (_) {
                    if (mfaEnabled) {
                      _codeFocus.requestFocus();
                    } else {
                      _submit(mfaEnabled: false);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: labelInField,
                    helperText: showPasswordError ? null : l10n.accountPasswordNotPin,
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {
                    _lastActiveField = _RemoveDeviceProofField.password;
                    if (_error != null) _error = null;
                  }),
                ),
              ),
              if (showPasswordError) _inlineError(theme),
            ],
          ),
        ),
        if (mfaEnabled) ...[
          const SizedBox(height: AppSpace.md),
          Container(
            key: _codeFieldKey,
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('removeDeviceCodeField'),
                  controller: _codeController,
                  focusNode: _codeFocus,
                  readOnly: _saving,
                  keyboardType: TextInputType.number,
                  autocorrect: false,
                  enableSuggestions: false,
                  scrollPadding: const EdgeInsets.only(bottom: 48),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(mfaEnabled: true),
                  decoration: InputDecoration(
                    labelText: l10n.mfaReauthCode,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {
                    _lastActiveField = _RemoveDeviceProofField.code;
                    if (_error != null) _error = null;
                  }),
                ),
                if (showCodeError) _inlineError(theme),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSubmitButton(
    AppLocalizations l10n,
    ThemeData theme,
    bool mfaEnabled,
    bool canSubmit, {
    bool fullWidth = false,
  }) =>
      FilledButton(
        key: const ValueKey('removeDeviceConfirmButton'),
        style: FilledButton.styleFrom(
          backgroundColor: theme.colorScheme.error,
          foregroundColor: theme.colorScheme.onError,
          minimumSize: fullWidth ? const Size.fromHeight(48) : null,
          padding: fullWidth
              ? const EdgeInsets.symmetric(horizontal: 20, vertical: 14)
              : null,
          shape: fullWidth
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))
              : null,
        ),
        onPressed: canSubmit ? () => _submit(mfaEnabled: mfaEnabled) : null,
        child: _saving
            ? SizedBox(
                key: const ValueKey('removeDeviceSavingSpinner'),
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: theme.colorScheme.onError,
                ),
              )
            : Text(l10n.removeDevice, textAlign: TextAlign.center),
      );

  Widget _buildCancelButton(
    AppLocalizations l10n, {
    bool fullWidth = false,
  }) =>
      TextButton(
        key: const ValueKey('removeDeviceCancelButton'),
        style: fullWidth ? TextButton.styleFrom(minimumSize: const Size.fromHeight(48)) : null,
        onPressed: _saving ? null : () => Navigator.of(context).pop(false),
        child: Text(l10n.cancel),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mfaEnabled = ref.watch(familyProvider).valueOrNull?.parent.mfaEnabled == true;
    final noAuthenticator = _reenroll || hasNoAuthenticator(ref, mfaEnabled: mfaEnabled);
    final canSubmit = !_saving && _passwordController.text.isNotEmpty;
    final setUpButton = SetUpAuthenticatorButton(onReturn: () => setState(() => _reenroll = false));
    final titleText = l10n.removeDeviceConfirmTitle(widget.isolatedModel);

    if (widget.fullScreen) {
      return PopScope(
        canPop: !_saving,
        child: Scaffold(
          key: const ValueKey('removeDeviceFullScreen'),
          resizeToAvoidBottomInset: true,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: IconButton(
              key: const ValueKey('removeDeviceCloseButton'),
              icon: const Icon(Icons.close),
              tooltip: l10n.cancel,
              onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            ),
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              key: const ValueKey('removeDeviceScrollView'),
              padding: const EdgeInsets.fromLTRB(
                AppSpace.lg,
                AppSpace.sm,
                AppSpace.lg,
                AppSpace.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _NonBreakingTitle(text: titleText, fullScreen: true),
                  const SizedBox(height: AppSpace.md),
                  _buildFields(context, l10n, theme, mfaEnabled, noAuthenticator),
                  const SizedBox(height: AppSpace.lg),
                  if (noAuthenticator)
                    setUpButton
                  else
                    _buildSubmitButton(l10n, theme, mfaEnabled, canSubmit, fullWidth: true),
                  const SizedBox(height: AppSpace.sm),
                  _buildCancelButton(l10n, fullWidth: true),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: _NonBreakingTitle(text: titleText, fullScreen: false),
        content: _buildFields(context, l10n, theme, mfaEnabled, noAuthenticator),
        actions: [
          _buildCancelButton(l10n),
          if (noAuthenticator) setUpButton else _buildSubmitButton(l10n, theme, mfaEnabled, canSubmit),
        ],
      ),
    );
  }
}

/// #1446 (UI/UX Bureau 7415319383 item 2): wraps the confirmation title at word
/// boundaries over up to 3 lines and steps down typography as needed so no word
/// breaks mid-word or clips even at 320x568 with 3.1x text scale.
///
/// Computes available width from `MediaQuery.sizeOf(context)` rather than
/// `LayoutBuilder` so `AlertDialog`'s `IntrinsicWidth` pass stays clean.
class _NonBreakingTitle extends StatelessWidget {
  final String text;
  final bool fullScreen;

  const _NonBreakingTitle({required this.text, required this.fullScreen});

  static bool _allWordsFit(
    List<String> words,
    TextStyle style,
    TextScaler textScaler,
    ui.TextDirection textDirection,
    double maxWidth,
  ) {
    if (!maxWidth.isFinite) return true;
    for (final word in words) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      if (painter.width > maxWidth) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final maxWidth = fullScreen
        ? (viewportWidth - AppSpace.lg * 2).clamp(160.0, double.infinity)
        : (viewportWidth - 128.0).clamp(200.0, 560.0);
    final candidates = <TextStyle>[
      theme.textTheme.titleLarge ?? const TextStyle(fontSize: 22),
      theme.textTheme.titleMedium ?? const TextStyle(fontSize: 16),
      theme.textTheme.titleSmall ?? const TextStyle(fontSize: 14),
      theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14),
    ];

    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    var chosen = candidates.last;
    for (final style in candidates) {
      if (_allWordsFit(words, style, textScaler, textDirection, maxWidth)) {
        chosen = style;
        break;
      }
    }
    if (!_allWordsFit(words, chosen, textScaler, textDirection, maxWidth)) {
      final baseSize = chosen.fontSize ?? 14.0;
      var widest = 0.0;
      for (final word in words) {
        final painter = TextPainter(
          text: TextSpan(text: word, style: chosen),
          textDirection: textDirection,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        if (painter.width > widest) widest = painter.width;
      }
      if (widest > 0 && widest > maxWidth) {
        final fitted = (baseSize * (maxWidth / widest) * 0.95).clamp(10.0, baseSize);
        chosen = chosen.copyWith(fontSize: fitted);
      }
    }
    return Text(
      text,
      key: const ValueKey('removeDeviceConfirmTitle'),
      style: chosen,
      softWrap: true,
      maxLines: 3,
      overflow: TextOverflow.visible,
    );
  }
}

/// Opens the pairing screen for [childId]; refreshes the family on return so a
/// newly claimed device shows up in the Overview tab.
Future<void> _pairDevice(
    BuildContext context, WidgetRef ref, String childId, {Widget? screen}) async {
  // #1290: a child still owed the "Daily routine" step gets it first; no pairing with an unconfirmed limit.
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => RoutineBeforePairing(childId: childId, child: screen ?? PairingQrScreen(childId: childId)),
    ),
  );
  ref.invalidate(familyProvider);
}

/// A group heading on the child card: which controls address this handset, which address the family (#969).
class _ScopeLabel extends StatelessWidget {
  final String label;
  const _ScopeLabel({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          const EdgeInsetsDirectional.fromSTEB(AppSpace.sm, AppSpace.xs, 0, 0),
      child: Text(label, style: Theme.of(context).textTheme.labelLarge),
    );
  }
}

/// The per-handset status line: waiting, or refused (#969). Silent when the newest command is acked.
class _DeviceControlLine extends ConsumerWidget {
  final String deviceId;
  const _DeviceControlLine({required this.deviceId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history =
        ref.watch(deviceCommandHistoryProvider(deviceId)).valueOrNull ??
            const <DeviceCommand>[];
    final line = deviceControlLine(history);
    if (line == DeviceControlLine.none) return const SizedBox.shrink();
    final l10n = context.l10n;
    final failed = line == DeviceControlLine.failed;
    return Padding(
      key: ValueKey(failed ? 'deviceControlFailed' : 'deviceControlPending'),
      padding: const EdgeInsetsDirectional.fromSTEB(
          AppSpace.sm, AppSpace.xxs, AppSpace.sm, 0),
      child: Text(
        failed ? l10n.deviceControlFailed : l10n.deviceControlPending,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: failed ? context.tokens.danger : context.tokens.warn,
            ),
      ),
    );
  }
}

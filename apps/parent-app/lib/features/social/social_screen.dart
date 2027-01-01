import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/models.dart';
import '../../core/date_formatting.dart';
import '../../core/ltr_isolate.dart';
import '../../core/social_sender.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../rules/app_info_off_notice.dart';
import '../rules/app_picker.dart' show AppIconBadge;
import '../rules/rules_behind_banner.dart';
import '../../providers/social_provider.dart';
import '../../providers/social_vote_provider.dart';
import '../../theme/app_tokens.dart';
import '../alerts/search_alert_words_section.dart'
    show formatSearchEngineLabel;
import '../coach/coach_card_section.dart';
import '../coach/coach_content.dart';
import '../content/search_safety_screen.dart' show searchEngineIcon;
import '../content/snippet_vault_modal.dart';
import '../../api/permission_errors.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/leave_unsaved.dart';
import '../../widgets/unsaved_child_notice.dart';
import 'social_app_catalog.dart';
import 'social_draft.dart';
import 'chat_identity_uncertainty.dart';
import 'quoted_message_text.dart';
import 'social_context_thread.dart';
import 'social_vote_controls.dart';

export 'social_app_catalog.dart' show kSocialApps, SocialAppInfo;

/// Standalone social-monitoring screen (route `/child/:id/social`).
class SocialScreen extends ConsumerStatefulWidget {
  final String childId;
  final String? concernId;
  const SocialScreen({super.key, required this.childId, this.concernId});

  @override
  ConsumerState<SocialScreen> createState() => _SocialScreenState();
}

class _SocialScreenState extends ConsumerState<SocialScreen> {
  SocialDraft _draft = SocialDraft();

  @override
  void didUpdateWidget(covariant SocialScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childId == widget.childId) return;
    _draft.dispose();
    _draft = SocialDraft();
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stored = ref.watch(rulesProvider(widget.childId)).valueOrNull;
    return ListenableBuilder(
      listenable: _draft,
      builder: (context, child) => LeaveUnsavedGuard(
        unsaved: _draft.hasUnsaved(stored),
        onDiscard: _draft.discard,
        child: child!,
      ),
      child: Scaffold(
        appBar: AppBar(title: Text(context.l10n.socialMonitoringTitle)),
        body: SocialSectionsView(childId: widget.childId, concernId: widget.concernId, draft: _draft),
      ),
    );
  }
}

/// The shared monitoring toggles, concerns vault and contact allowlist. Used by
/// [SocialScreen] and in the child-detail Social tab.
class SocialSectionsView extends ConsumerStatefulWidget {
  final String childId;
  final String? concernId;

  /// Held by the page, which asks before it closes with unsaved choices (#2550).
  final SocialDraft draft;
  const SocialSectionsView({super.key, required this.childId, this.concernId, required this.draft});

  @override
  ConsumerState<SocialSectionsView> createState() => _SocialSectionsViewState();
}

class _SocialSectionsViewState extends ConsumerState<SocialSectionsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _concernAnchorKeys = {};

  GlobalKey _concernAnchorKey(String eventId) =>
      _concernAnchorKeys.putIfAbsent(eventId, GlobalKey.new);

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _keepVisibleConcern(
    AsyncValue<List<SocialConcernEvent>>? previous,
    AsyncValue<List<SocialConcernEvent>> next,
  ) {
    if (next is! AsyncData<List<SocialConcernEvent>>) return;
    final oldItems = previous?.valueOrNull;
    if (oldItems == null || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    GlobalKey? anchorKey;
    double? anchorRevealOffset;
    for (final event in oldItems) {
      final key = _concernAnchorKeys[event.id];
      final render = key?.currentContext?.findRenderObject();
      if (render == null) continue;
      final revealOffset =
          RenderAbstractViewport.of(render).getOffsetToReveal(render, 0).offset;
      if (revealOffset <= position.pixels) {
        anchorKey = key;
        anchorRevealOffset = revealOffset;
      } else {
        break;
      }
    }
    final key = anchorKey;
    final oldRevealOffset = anchorRevealOffset;
    if (key == null || oldRevealOffset == null) return;
    final offsetFromAnchor = position.pixels - oldRevealOffset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final render = key.currentContext?.findRenderObject();
      if (render == null) return;
      final newRevealOffset =
          RenderAbstractViewport.of(render).getOffsetToReveal(render, 0).offset;
      final offset = newRevealOffset + offsetFromAnchor;
      final currentPosition = _scrollController.position;
      final correction = offset - currentPosition.pixels;
      if (correction.abs() > 0.5) {
        if (currentPosition.activity?.isScrolling == true) {
          currentPosition.correctBy(correction);
          currentPosition.notifyListeners();
        } else {
          currentPosition.jumpTo(offset);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(socialEventsProvider(widget.childId), _keepVisibleConcern);
    return RefreshIndicator(
      onRefresh: () async {
        try {
          final concerns = socialEventsProvider(widget.childId);
          ref.invalidate(concerns);
          await ref.read(concerns.future);
        } catch (_) {
          // ConcernsSection renders the provider's error and retry action.
        }
      },
      child: _sections(),
    );
  }

  Widget _sections() => Column(
        children: [
          // Issue #475 follow-up: these four sections write rules (monitoring toggles, contact
          // allowlist), so the line lives with them rather than with the wrapper — the child-detail
          // Social tab renders this view directly and would otherwise show nothing (Claude, #522).
          RulesBehindBanner(childId: widget.childId),
          Expanded(
            child: ListView(
              key: const ValueKey('socialSectionsList'),
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppSpace.lg),
              children: [
                if (widget.concernId != null) ...[
                  ConcernsSection(childId: widget.childId, concernId: widget.concernId),
                  const SizedBox(height: AppSpace.xl),
                ],
                MonitoringTogglesSection(childId: widget.childId, draft: widget.draft),
                if (widget.concernId == null) ...[
                  const SizedBox(height: AppSpace.xl),
                  ConcernsSection(
                    childId: widget.childId,
                    anchorKeyBuilder: _concernAnchorKey,
                  ),
                ],
                const SizedBox(height: AppSpace.xl),
                AllowlistSection(childId: widget.childId, draft: widget.draft),
              ],
            ),
          ),
        ],
      );
}

Color socialSeverityColor(String severity, [BuildContext? context]) =>
    (context?.tokens ?? AppTokens.light).severityDot(severity);

// NOTE: no brand icons in Material — closest generic glyphs per app.
IconData socialAppIcon(String appKey) => switch (appKey) {
      'whatsapp' => Icons.chat,
      'instagram' => Icons.photo_camera_outlined,
      'tiktok' => Icons.music_note,
      'snapchat' => Icons.bolt,
      'twitter' => Icons.alternate_email,
      'x' => Icons.alternate_email,
      'discord' => Icons.headset_mic_outlined,
      'roblox' => Icons.sports_esports,
      'line' => Icons.message_outlined,
      'youtube' => Icons.smart_display_outlined,
      'telegram' => Icons.send_outlined,
      'reddit' => Icons.forum_outlined,
      'messenger' => Icons.chat_bubble_outline,
      'facebook' => Icons.facebook, // #1358
      'facebook_lite' => Icons.facebook, // #1470: the same glyph; the row label distinguishes it
      _ => Icons.apps,
    };

String socialAppLabel(
  String appKey, [
  AppLocalizations? l10n,
  bool secondCopy = false,
]) {
  String base = appKey.isEmpty
      ? (l10n?.unknownApp ?? 'Unknown app')
      : appKey[0].toUpperCase() + appKey.substring(1);
  for (final a in kSocialApps) {
    if (a.appKey == appKey) {
      base = a.label;
      break;
    }
  }
  if (!secondCopy) return base;
  return l10n?.socialAppSecondCopy(base) ?? '$base (second copy)';
}

/// #1305 item 4: the engine of a search row (`search:youtube` → `youtube`), or null for a message row.
String? socialSearchEngine(String appKey) {
  if (!appKey.startsWith('search:')) return null;
  final engine = appKey.substring('search:'.length);
  return engine.isEmpty ? null : engine;
}

String formatRelativeTime(DateTime? at, [AppLocalizations? l10n]) {
  if (at == null) return l10n?.timeUnknown ?? 'unknown time';
  final diff = DateTime.now().difference(at.toLocal());
  if (diff.isNegative || diff.inMinutes < 1)
    return l10n?.relativeJustNow ?? 'just now';
  if (diff.inHours < 1)
    return l10n?.relativeMinutesAgo(diff.inMinutes) ?? '${diff.inMinutes}m ago';
  if (diff.inDays < 1)
    return l10n?.relativeHoursAgo(diff.inHours) ?? '${diff.inHours}h ago';
  return l10n?.relativeDaysAgo(diff.inDays) ?? '${diff.inDays}d ago';
}

/// Roadmap 4.5: the icon a call's direction earns.
///
/// `incoming`, `outgoing` and `missed` are measurements. **Anything else is neutral** — the phone-side parser
/// sends `unknown` for a WhatsApp call, because WhatsApp keeps the ongoing-call notification for outgoing
/// calls too, and an arrow there would state a direction nobody measured (#523, Claude's review).
IconData callIconFor(String direction) => switch (direction) {
      'outgoing' => Icons.call_made,
      'incoming' => Icons.call_received,
      'missed' => Icons.call_missed,
      _ => Icons.call,
    };

/// Roadmap 4.5: the duration a call's row may claim.
///
/// **Nothing** for a missed call or when the agent sent no duration — `0:00` would say the call connected and
/// ended instantly — and a leading `≈` when the agent measured it from notifications rather than timing it.
Widget? callDurationText(ActivityEvent event, BuildContext context) {
  final seconds = event.durationSec;
  if (event.direction == 'missed' || seconds == null) return null;
  final mmss = formatDurationMmSs(seconds);
  return Text(event.durationApprox ? '≈ $mmss' : mmss);
}

String formatDurationMmSs(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}

/// Feature switch for UX Final Decisions **P-17** (#1179). Enable with
/// `--dart-define=OSRA_UX_P17=true`, or override [p17SocialEnabledProvider] in tests. When it is false the
/// section keeps the per-app switches it shipped with, which is the fallback the Bureau's build condition asks
/// for: a screen can be turned off on the morning of a test without a revert.
const bool kEnableUxP17Social = bool.fromEnvironment(
  'OSRA_UX_P17',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p17SocialEnabledProvider = Provider<bool>((ref) => kEnableUxP17Social);

/// The page's [SocialDraft] in a section, or the section's own one when it stands alone.
///
/// Kept alive in the lazy list while it saves and while its notice is shown: a section that is scrolled away then
/// still has to say how the save ended, and its notice would go with it.
mixin _SocialDraftSection<T extends ConsumerStatefulWidget>
    on ConsumerState<T>, AutomaticKeepAliveClientMixin<T>, ChildVisitGuard<T> {
  SocialDraft? get pageDraft;
  SocialDraft? _own;
  late SocialDraft draft;

  @override
  bool get wantKeepAlive => draft.savingMonitoring || draft.savingTrusted || hasVisitNotice;

  @override
  void visitNoticeClosed() => updateKeepAlive();

  @override
  void initState() {
    // Before the keep-alive mixin's own turn, which asks the draft.
    _take();
    super.initState();
  }

  void _take() {
    draft = pageDraft ?? (_own = SocialDraft());
    draft.addListener(_changed);
  }

  /// Takes the draft of the child or page that is shown now.
  void renewDraft() {
    draft.removeListener(_changed);
    _own?.dispose();
    _own = null;
    _take();
  }

  void _changed() {
    if (!mounted) return;
    updateKeepAlive();
    setState(() {});
  }

  /// The rules as the server has them after a save: its answer, or a new read when the answer does not say.
  Future<RuleSet> storedAfter(Dio api, String childId, Response<dynamic> answer, String field) async {
    var data = answer.data;
    if (data is! Map || data[field] == null) data = (await api.get('/v1/rules/$childId')).data;
    return RuleSet.fromJson(Map<String, dynamic>.from(data as Map));
  }

  @override
  void dispose() {
    draft.removeListener(_changed);
    _own?.dispose();
    super.dispose();
  }
}

/// Section (a): per-app monitoring rows, initialized from
/// RuleSet.socialMonitoring (absent = ON); Save PUTs the full ruleset with
/// the merged socialMonitoring map.
class MonitoringTogglesSection extends ConsumerStatefulWidget {
  final String childId;
  final SocialDraft? draft;
  const MonitoringTogglesSection({super.key, required this.childId, this.draft});

  @override
  ConsumerState<MonitoringTogglesSection> createState() =>
      _MonitoringTogglesSectionState();
}

class _MonitoringTogglesSectionState
    extends ConsumerState<MonitoringTogglesSection>
    with AutomaticKeepAliveClientMixin, ChildVisitGuard, _SocialDraftSection {
  static const _bannerDismissedKey = 'social_new_apps_banner_dismissed_v1';

  @override
  SocialDraft? get pageDraft => widget.draft;
  bool get _saving => draft.savingMonitoring;
  bool _showNewAppsBanner = false;

  @override
  void didUpdateWidget(covariant MonitoringTogglesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childId == widget.childId && oldWidget.draft == widget.draft) return;
    renewDraft();
    beginChildVisit();
  }

  void _retrySave(ChildVisit visit) {
    if (_saving || !isCurrentVisit(visit)) return;
    _save();
  }

  @override
  void initState() {
    super.initState();
    _loadBannerPreference();
  }

  Future<void> _loadBannerPreference() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _showNewAppsBanner = !(prefs.getBool(_bannerDismissedKey) ?? false);
    });
  }

  Future<void> _dismissNewAppsBanner() async {
    setState(() => _showNewAppsBanner = false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_bannerDismissedKey, true);
  }

  Widget _inAppSearchTile(RuleSet ruleSet) => FittingSwitchTile(
        switchKey: const ValueKey('socialInAppSearchSwitch'),
        adaptive: true,
        contentPadding: EdgeInsets.zero,
        title: context.l10n.socialInAppSearchTitle,
        subtitle: Text(
          context.l10n.socialInAppSearchDesc,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
        ),
        value: draft.appValue(ruleSet, kInAppSearchKey),
        onChanged: _saving ? null : (v) => draft.chooseApp(kInAppSearchKey, v),
      );

  Future<RuleSet> _fetchLatestRuleSet(String childId) async {
    final res = await ref.read(apiClientProvider).raw.get('/v1/rules/$childId');
    if (res.data is Map) {
      return RuleSet.fromJson(Map<String, dynamic>.from(res.data as Map));
    }
    return ref.read(rulesProvider(childId)).valueOrNull ?? const RuleSet();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final childId = widget.childId;
    final visit = visitFor(childId);
    final refreshSavedRules = savedRulesRefresher(visit);
    final unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'social');
    final api = ref.read(apiClientProvider).raw;
    final draft = this.draft;
    final edits = draft.monitoringChanges(ref.read(rulesProvider(childId)).valueOrNull);
    if (edits.isEmpty) return;
    var saved = false;
    draft.sendMonitoring(edits);
    try {
      late final Response<dynamic> answer;
      for (var attempt = 0; attempt < 2; attempt++) {
        // Re-read the latest ruleset before writing so another guardian's opt-out is preserved
        // when this screen only edited a different key (#1856 / osra-security#157).
        final latestRuleSet = await _fetchLatestRuleSet(childId);
        if (!isCurrentVisit(visit)) return unsaved.show();
        final body = latestRuleSet.toJson();
        final mergedSocial = Map<String, bool>.from(latestRuleSet.socialMonitoring)
          ..remove('x');
        for (final app in kSocialApps) {
          mergedSocial[app.appKey] = edits.containsKey(app.appKey)
              ? edits[app.appKey]!
              : socialMonitoringEnabled(latestRuleSet.socialMonitoring, app.appKey);
        }
        // Only write `in_app_search` when this guardian explicitly toggled it; otherwise keep
        // the server's latest stored value untouched (absent stays absent; false stays false).
        if (edits.containsKey(kInAppSearchKey)) {
          mergedSocial[kInAppSearchKey] = edits[kInAppSearchKey]!;
        }
        body['socialMonitoring'] = mergedSocial;
        final selectionVersion = socialMonitoringSelectionVersion(latestRuleSet);
        if (selectionVersion != null) {
          body['expectedRulesVersion'] = selectionVersion;
          body['socialMonitoringSelection'] = true;
        }
        try {
          answer = await api.put('/v1/rules/$childId', data: body);
          break;
        } on DioException catch (e) {
          if (e.response?.statusCode == 409 && attempt == 0) {
            if (!isCurrentVisit(visit)) return unsaved.show();
            continue;
          }
          rethrow;
        }
      }
      refreshSavedRules();
      final stored = await storedAfter(api, childId, answer, 'socialMonitoring');
      saved = SocialDraft.monitoringHolds(stored, edits);
      if (!isCurrentVisit(visit)) return saved ? null : unsaved.show();
      if (!saved) {
        // #2550: the server took the request but holds another value, so nothing may say "saved".
        showVisitNotice(showErrorSnackBar(context, l10n.saveFailedServer, onRetry: () => _retrySave(visit)));
        return;
      }
      await _reloaded(childId);
      if (!isCurrentVisit(visit)) return;
      showVisitNotice(ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.monitoringSaved))));
    } on DioException catch (e) {
      if (!isCurrentVisit(visit)) return unsaved.show();
      showVisitNotice(showErrorSnackBar(
        context,
        saveErrorText(l10n, e),
        onRetry: () => _retrySave(visit),
      ));
    } finally {
      draft.endMonitoring(saved: saved);
    }
  }

  /// Waits for the refreshed rules, so that a saved switch does not show its old value for a moment.
  Future<void> _reloaded(String childId) async {
    try {
      await ref.read(rulesProvider(childId).future);
    } catch (_) {
      // The save went through; the section shows its own load error.
    }
  }

  /// The shape this section shipped with, kept as the switch-off fallback (`OSRA_UX_P17=false`).
  Widget _legacyAppTile(RuleSet ruleSet, SocialAppInfo app, InstalledApp? installed) {
    final l10n = context.l10n;
    final value = draft.appValue(ruleSet, app.appKey);
    return SwitchListTile(
      key: ValueKey('socialAppRow-${app.appKey}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      horizontalTitleGap: AppSpace.sm,
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(app.appKey == 'youtube'
          ? l10n.socialCommentsAndChats
          : value
              ? l10n.socialChecking
              : l10n.socialOff),
      secondary: installed == null
          ? Icon(socialAppIcon(app.appKey))
          : AppIconBadge(app: installed, size: 32),
      value: value,
      onChanged: _saving ? null : (v) => draft.chooseApp(app.appKey, v),
    );
  }

  /// P-17 (`#1179`, Bureau row): the parent reads the **device-reported state** of each app in words —
  /// «جاهز» / «محدود» / «غير متاح» / «غير موجود في هذا الإصدار» from the capability report, and `Off` when the
  /// parent turned that app off. There is no switch: a switch claims instant coverage the phone has not
  /// reported. Tapping the row opens the two choices instead (on / off).
  Widget _appTile(RuleSet ruleSet, SocialAppInfo app, InstalledApp? installed, {required String? scanState}) {
    final l10n = context.l10n;
    final value = draft.appValue(ruleSet, app.appKey);
    final state = value
        ? switch (scanState) {
            // Ahmed's point 1 (14:16) and Claude's ruling at 14:18: a phone that reports `ready` said so, and
            // the changelog promises the word. "Checking" stays for a phone that has not reported at all.
            'ready' => l10n.phoneSetupStateReady,
            'degraded' => l10n.phoneSetupStateDegraded,
            'unavailable' => l10n.phoneSetupStateUnavailable,
            'not_supported' => l10n.phoneSetupStateNotSupported,
            _ => l10n.socialChecking,
          }
        : l10n.socialOff;
    return ListTile(
      key: ValueKey('socialAppRow-${app.appKey}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      horizontalTitleGap: AppSpace.sm,
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(state, key: ValueKey('socialAppState-${app.appKey}')),
          if (value && app.appKey == 'youtube') Text(l10n.socialCommentsAndChats),
        ],
      ),
      leading: installed == null
          ? Icon(socialAppIcon(app.appKey))
          : AppIconBadge(app: installed, size: 32),
      trailing: const Icon(Icons.chevron_right, size: 20),
      enabled: !_saving,
      onTap: _saving ? null : () => _chooseFor(ruleSet, app),
    );
  }

  /// The two choices, in a sheet rather than on a switch. Nothing is saved here: the section keeps its own
  /// Save button, so a parent can change several apps before anything reaches the phone.
  Future<void> _chooseFor(RuleSet ruleSet, SocialAppInfo app) async {
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final value = draft.appValue(ruleSet, app.appKey);
        Widget choice(String key, String label, bool selected, bool on) => ListTile(
              key: ValueKey(key),
              title: Text(label),
              trailing: selected ? const Icon(Icons.check) : null,
              onTap: () {
                Navigator.of(ctx).pop();
                draft.chooseApp(app.appKey, on);
              },
            );
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(socialAppIcon(app.appKey)),
                title: Text(app.label, style: Theme.of(ctx).textTheme.titleMedium),
              ),
              const Divider(height: 1),
              choice('socialAppOn-${app.appKey}', l10n.socialChecking, value, true),
              choice('socialAppOff-${app.appKey}', l10n.socialOff, !value, false),
            ],
          ),
        );
      },
    );
  }

  Widget _loadedContent(RuleSet ruleSet, InstalledAppsReport report) {
    final l10n = context.l10n;
    final installed = installedSocialAppsByKey(report);
    // Flip4, 11 Dec: a phone that has not sent its app list yet (a fresh pairing does not until its next upload)
    // is "not known", not "nothing installed". Splitting on an empty report put all 14 monitored apps under
    // "not on the phone", so until a list arrives every app stays in the main list with a line that says why.
    final inventoryPending = report.reportedAt == null && report.apps.isEmpty;
    final present = sortedSocialApps(kSocialApps.where(
        (app) => inventoryPending || installed.containsKey(app.appKey)));
    final absent = inventoryPending
        ? const <SocialAppInfo>[]
        : sortedSocialApps(
            kSocialApps.where((app) => !installed.containsKey(app.appKey)));
    final family = ref.watch(familyProvider).valueOrNull;
    final devices = family?.devicesFor(widget.childId) ?? const <Device>[];
    final child = family?.children.where((c) => c.id == widget.childId).firstOrNull;
    // P-17 (Fix 8): an iPhone child's apps are not scanned for messages yet, and the section must say so
    // rather than show a list of "Checking" rows nothing is checking.
    // P-17 sits behind its own switch: off restores the rows this screen shipped with, which is the fallback
    // the Bureau's build condition asks for.
    final uxP17 = ref.watch(p17SocialEnabledProvider);
    final iphoneOnly =
        uxP17 && devices.isNotEmpty && devices.every((d) => d.platform == 'ios');
    // The server's word for the notification access this section depends on (ADR-0034): `ready`, `degraded`,
    // `unavailable`, `not_supported`. Absent means the phone never reported, and the row stays "Checking".
    // With more than one phone the row shows the **weakest** reported state — never "Ready" while another of
    // the child's phones cannot scan (Ahmed's point 2, Claude's ruling at 14:18: not_supported < unavailable <
    // degraded < ready). A state this build does not know ranks weakest, so it can never read as Ready.
    const stateRank = {'not_supported': 0, 'unavailable': 1, 'degraded': 2, 'ready': 3};
    final scanState = devices
        .map((d) => d.setup?.feature('notification_scan'))
        .whereType<String>()
        .fold<String?>(
          null,
          (worst, state) => worst == null ||
                  (stateRank[state] ?? 0) < (stateRank[worst] ?? 0)
              ? state
              : worst,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (iphoneOnly)
          Card(
            key: const ValueKey('socialIphoneNotYet'),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Text(l10n.appsNotYetOnIphone),
            ),
          ),
        if (!iphoneOnly) ...[
          if (AppInfoOffNotice.forDevices(devices, olderListShown: report.apps.isNotEmpty) case final notice?)
            notice
          else if (inventoryPending)
            Padding(
              key: const ValueKey('socialInventoryPending'),
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Text(
                '${l10n.installedAppsEmpty}. ${l10n.installedAppsEmptyHint}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          for (final app in present)
            uxP17
                ? _appTile(ruleSet, app, installed[app.appKey], scanState: scanState)
                : _legacyAppTile(ruleSet, app, installed[app.appKey]),
          if (absent.isNotEmpty)
            ExpansionTile(
              key: const ValueKey('socialNotInstalledGroup'),
              tilePadding: EdgeInsets.zero,
              title: Text(l10n.socialNotOnChildPhone(
                  isRtlLanguageCode(context.localeName)
                      ? '\u{2068}${child?.displayName ?? l10n.unknown}\u{2069}'
                      : child?.displayName ?? l10n.unknown,
                  absent.length)),
              children: [
                for (final app in absent)
                  uxP17
                      ? _appTile(ruleSet, app, null, scanState: scanState)
                      : _legacyAppTile(ruleSet, app, null),
              ],
            ),
          const Divider(height: AppSpace.lg),
          _inAppSearchTile(ruleSet),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
          child: Text(l10n.socialPrivacyLine,
              style: Theme.of(context).textTheme.bodySmall),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            key: const ValueKey('socialSaveMonitoring'),
            // #2550: only when there is something to save.
            onPressed: _saving || iphoneOnly || draft.monitoringChanges(ruleSet).isEmpty ? null : _save,
            child: Text(_saving ? l10n.saving : l10n.saveMonitoring),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final rules = ref.watch(rulesProvider(widget.childId));
    final inventory = ref.watch(installedAppsProvider(widget.childId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_showNewAppsBanner)
          MaterialBanner(
            key: const ValueKey('socialNewAppsBanner'),
            content: Text(l10n.socialNewAppsBanner),
            leading: const Icon(Icons.new_releases_outlined),
            // UI/UX Bureau, 14:09: at 320 px and 200% text, an action beside the content squeezed it into a
            // seven-line column. On its own row the text keeps its width.
            forceActionsBelow: true,
            actions: [
              TextButton(
                onPressed: _dismissNewAppsBanner,
                child: Text(l10n.dismiss),
              ),
            ],
          ),
        Text(l10n.socialCheckMessagesIn,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        rules.when(
          loading: () => const Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorRetryView(
            message: friendlyErrorText(l10n, e, () => l10n.rulesLoadFailed),
            onRetry: () => ref.invalidate(rulesProvider(widget.childId)),
          ),
          data: (ruleSet) => inventory.when(
            // Every save refreshes the family, and the list of apps with it. A spinner in its place made the page jump,
            // took this section off the screen and "Monitoring saved" with it (#2550).
            skipLoadingOnReload: true,
            loading: () => const Padding(
                padding: EdgeInsets.all(AppSpace.lg),
                child: Center(child: CircularProgressIndicator())),
            error: (e, _) => ErrorRetryView(
              message: friendlyErrorText(
                  l10n, e, () => l10n.installedAppsLoadFailed),
              onRetry: () =>
                  ref.invalidate(installedAppsProvider(widget.childId)),
            ),
            data: (report) => _loadedContent(ruleSet, report),
          ),
        ),
      ],
    );
  }
}

/// Section (b): the decrypted concerns vault as severity-colored cards with
/// concern chips and an expandable preview.
class ConcernsSection extends ConsumerWidget {
  final String childId;
  final String? concernId;
  final Key Function(String eventId)? anchorKeyBuilder;
  const ConcernsSection({
    super.key,
    required this.childId,
    this.concernId,
    this.anchorKeyBuilder,
  });

  Widget _card(SocialConcernEvent event, {bool initiallyExpanded = false}) {
    final card = _ConcernCard(
      key: ValueKey(event.id),
      event: event,
      initiallyExpanded: initiallyExpanded,
    );
    final anchorKey = anchorKeyBuilder?.call(event.id);
    return anchorKey == null ? card : KeyedSubtree(key: anchorKey, child: card);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final events = ref.watch(socialEventsProvider(childId));
    final target = concernId;
    final focusProvider = target == null
        ? null
        : socialConcernProvider((childId: childId, eventId: target));
    final focus = focusProvider == null ? null : ref.watch(focusProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Feature #24: vault trust copy — snippets leave the device encrypted.
        Card(
          color: Theme.of(context).colorScheme.primaryContainer,
          child: ListTile(
            dense: true,
            leading: const Icon(Icons.lock_outline),
            title: Text(l10n.vaultTrustCopy),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Text(l10n.concerns, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        if (focus != null)
          focus.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => ErrorRetryView(
              message:
                  friendlyErrorText(l10n, error, () => l10n.rulesLoadFailed),
              onRetry: () => ref.invalidate(focusProvider!),
            ),
            data: (items) {
              final event = items.firstOrNull;
              if (event == null || event.preview.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                  child: Text(l10n.socialAlertPreviewExpiredTitle),
                );
              }
              return _card(event, initiallyExpanded: true);
            },
          ),
        events.when(
          loading: () => const Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorRetryView(
            message: friendlyErrorText(l10n, e, () => l10n.rulesLoadFailed),
            onRetry: () => ref.invalidate(socialEventsProvider(childId)),
          ),
          data: (items) {
            // #1305 item 4 / UI/UX 7259025381: an unflagged search is activity, not a concern. It gets a
            // plain row in its own group (newest 5, no tint, no votes); only flagged searches stay cards.
            final searches = [
              for (final e in items)
                if (isPlainSearchRow(e) && e.id != target) e
            ];
            final concerns = [
              for (final e in items)
                if (!isPlainSearchRow(e) && e.id != target) e
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (concerns.isEmpty && target == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
                    child: Center(child: Text(l10n.noConcernsDetected)),
                  )
                else
                  for (final e in concerns) _card(e),
                if (searches.isNotEmpty)
                  SearchActivityGroup(searches: searches.take(5).toList()),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// #1305 item 4: a search the classifier did not flag (`severity: info`) shows as a plain activity row.
bool isPlainSearchRow(SocialConcernEvent e) =>
    socialSearchEngine(e.app) != null && e.severity == 'info';

/// "Searched: “query”" with the label on its own line when the whole row does not fit on one line, so a
/// narrow Arabic layout never splits the query inside its quote marks (UI/UX 7259025381).
String searchRowText(AppLocalizations l10n, String query,
    {required bool breakLine}) {
  final text = l10n.socialSearchedRow(quotedMessageInline(l10n, query));
  if (!breakLine) return text;
  final isolate = text.indexOf(RegExp('[\u2066-\u2068]'));
  final cut = isolate <= 0 ? -1 : text.lastIndexOf(' ', isolate);
  return cut <= 0 ? text : '${text.substring(0, cut)}\n${text.substring(cut + 1)}';
}

/// The newest unflagged searches, grouped under the engine name. No tint, no votes, no vault.
class SearchActivityGroup extends StatelessWidget {
  final List<SocialConcernEvent> searches;
  const SearchActivityGroup({super.key, required this.searches});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final engine = socialSearchEngine(searches.first.app) ?? 'youtube';
    return Column(
      key: const ValueKey('searchActivityGroup'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpace.md),
        Row(children: [
          Icon(searchEngineIcon(engine), size: 20, color: muted),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              formatSearchEngineLabel(engine, l10n),
              style: theme.textTheme.titleSmall,
            ),
          ),
        ]),
        for (final e in searches)
          LayoutBuilder(builder: (context, constraints) {
            final oneLine = searchRowText(l10n, e.preview, breakLine: false);
            final painter = TextPainter(
              text: TextSpan(text: oneLine, style: theme.textTheme.bodyLarge),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout();
            // ListTile: 16 + 24 icon + 16 gap on the start side, 16 on the end side.
            final fits = painter.width <= constraints.maxWidth - 72;
            return ListTile(
              key: ValueKey('searchRow-${e.id}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.search, color: muted),
              title: Text(searchRowText(l10n, e.preview, breakLine: !fits)),
              subtitle: Text(formatRelativeTime(e.createdAt, l10n)),
            );
          }),
      ],
    );
  }
}

class _ConcernCard extends ConsumerStatefulWidget {
  final SocialConcernEvent event;

  final bool initiallyExpanded;
  const _ConcernCard(
      {super.key, required this.event, this.initiallyExpanded = false});

  @override
  ConsumerState<_ConcernCard> createState() => _ConcernCardState();
}

class _ConcernCardState extends ConsumerState<_ConcernCard> {
  late bool _expanded = widget.initiallyExpanded;
  bool _editingVote = false;

  @override
  void didUpdateWidget(covariant _ConcernCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.event.id != widget.event.id) _editingVote = false;
  }

  double _textWidth(BuildContext context, String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final l10n = context.l10n;
    final vote = ref.watch(socialVoteProvider(e.id));
    // #1305 item 4: a YouTube search reads "Searched: …" with the query, not a sender.
    final searchEngine = socialSearchEngine(e.app);
    final contactText = searchEngine != null
        // FSI…PDI isolates the query, so a Latin search keeps its own order and its quote marks inside an
        // Arabic line (frames at 320 px / 200% showed «minecraft / tips» split across the marks without it).
        ? l10n.socialSearchedRow(quotedMessageInline(l10n, e.preview))
        : socialSenderDisplayName(e.contact) ?? l10n.unknownContact;
    final controls = SocialVoteControls(
      eventId: e.id,
      compact: true,
      editing: _editingVote,
      onEditingChanged: (editing) => setState(() => _editingVote = editing),
    );
    return Card(
      color: socialSeverityColor(e.severity, context).withValues(alpha: 0.07),
      child: LayoutBuilder(builder: (context, constraints) {
        final large = isLargeText(context);
        final rowWidth = constraints.maxWidth;
        final trailingRowWidth = rowWidth - 120;
        final controlsWidth = vote.isUnavailable
            ? 0.0
            : measureCompactVoteControlWidth(
                context,
                _editingVote ? null : vote.ownVerdict,
              );
        // A flagged search breaks after its label when it cannot fit, like the plain rows.
        final contact = Text(
          searchEngine != null &&
                  _textWidth(context, contactText) > trailingRowWidth
              ? searchRowText(l10n, e.preview, breakLine: true)
              : contactText,
          maxLines: searchEngine == null && !large ? 1 : null,
          overflow: searchEngine == null && !large ? TextOverflow.ellipsis : null,
        );
        final contactWithMarker = e.contactUncertain && searchEngine == null
            ? Row(
                children: [
                  Flexible(child: contact),
                  const ChatIdentityUncertaintyMarker(),
                ],
              )
            : contact;
        // At large text the app's icon goes above the words, so that the row's whole width is theirs.
        final stacked = large || controlsWidth > 0 &&
            (controlsWidth + AppSpace.sm > trailingRowWidth / 2 ||
                _textWidth(context, contactText) + AppSpace.sm + controlsWidth +
                        (e.contactUncertain && searchEngine == null ? 48 : 0) >
                    trailingRowWidth);
        final appIcon = Icon(
          searchEngine != null ? Icons.search : socialAppIcon(e.app),
          // UI/UX 7259025381: the dot palette's amber is under 3:1 on the tinted card; a search icon
          // uses the readable text pair instead.
          color: searchEngine != null
              ? context.tokens.severityText(e.severity)
              : socialSeverityColor(e.severity, context),
        );
        return ExpansionTile(
          initiallyExpanded: widget.initiallyExpanded,
          leading: large ? null : appIcon,
          tilePadding: large ? const EdgeInsets.symmetric(horizontal: AppSpace.md) : null,
          title: stacked
              ? Row(
                  children: [
                    if (large) appIcon,
                    const Spacer(),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: const Icon(Icons.expand_more),
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: contactWithMarker),
                    const SizedBox(width: AppSpace.sm),
                    controls,
                  ],
                ),
          showTrailingIcon: !stacked,
          onExpansionChanged: (expanded) {
            setState(() => _expanded = expanded);
          },
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (stacked) ...[
                contactWithMarker,
                const SizedBox(height: AppSpace.sm),
                controls,
                const SizedBox(height: AppSpace.sm),
              ],
              Text(
                  '${searchEngine != null ? formatSearchEngineLabel(searchEngine, l10n) : socialAppLabel(e.app, l10n)} · ${e.createdAt == null ? l10n.timeUnknown : l10n.alertDetailRecorded(formatRelativeTime(e.createdAt, l10n))}'),
              if (e.concernTypes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.xs),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: AppSpace.xs,
                    children: [
                      for (final t in e.concernTypes)
                        FittingChip(l10n.searchRiskCategory(t)),
                    ],
                  ),
                ),
            ],
          ),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                    AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
                child: e.hasContext
                    ? SocialContextThread(
                        flaggedText: e.preview.isEmpty
                            ? l10n.noPreviewAvailable
                            : e.preview,
                        severity: e.severity,
                        flaggedDirection: e.flaggedDirection,
                        before: e.contextBefore,
                        after: e.contextAfter,
                      )
                    : SizedBox(
                        width: double.infinity,
                        child: QuotedMessageText(
                          e.preview.isEmpty ? l10n.noPreviewAvailable : e.preview,
                        ),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  icon: const Icon(Icons.lock_open, size: 16),
                  label: Text(l10n.viewInDecryptionVault),
                  onPressed: () => SnippetVaultModal.show(
                    context,
                    title: contactText,
                    snippet: e.preview,
                    severity: e.severity,
                    concernTypes: e.concernTypes,
                    sourceLabel: searchEngine != null
                        ? formatSearchEngineLabel(searchEngine, l10n)
                        : socialAppLabel(e.app, l10n),
                    timestamp: e.createdAt,
                    eventId: e.id,
                    flaggedDirection: e.flaggedDirection,
                    senderIsService: e.senderIsService,
                    contextBefore: e.contextBefore,
                    contextAfter: e.contextAfter,
                  ),
                ),
              ),
            ),
            // Feature #16 / #1575: same coaching card as alert details,
            // keyed off the AI concern types and service-sender flag.
            if (coachCardForSender(
                  'social_concern',
                  concernTypes: e.concernTypes,
                  flaggedDirection: e.flaggedDirection,
                  senderIsService: e.senderIsService,
                  severity: e.severity,
                )
                case final card?)
              CoachCardSection(card: card),
          ],
        );
      }),
    );
  }
}

/// Insights call and SMS detail, day-grouped newest first (#6, #1349).
class CallsSmsSection extends ConsumerWidget {
  final String childId;
  final int? days;
  const CallsSmsSection({super.key, required this.childId, this.days});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final provider = activityProvider((childId: childId, days: days));
    final activity = ref.watch(provider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // NOTE: iOS agent cannot observe calls/texts (no public API) — keep
        // the section but tell parents why it may stay empty.
        Text(l10n.iosNoCallMonitoring,
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: AppSpace.xs),
        activity.when(
          loading: () => const Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorRetryView(
            message: friendlyErrorText(l10n, e, () => l10n.reportLoadFailed),
            onRetry: () => ref.invalidate(provider),
          ),
          data: (items) {
            if (items.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
                child: Center(child: Text(l10n.noCallsOrTexts)),
              );
            }
            // Group by local day, most recent first.
            final groups = <String, List<ActivityEvent>>{};
            final order = <String>[];
            for (final e in items) {
              final day = e.ts == null ? 'Unknown' : dayKey(e.ts!.toLocal());
              if (!groups.containsKey(day)) {
                groups[day] = [];
                order.add(day);
              }
              groups[day]!.add(e);
            }
            order.sort((a, b) => b.compareTo(a));
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final day in order) ...[
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                        AppSpace.xs, AppSpace.md, AppSpace.xs, AppSpace.xxs),
                    child: Text(_dayLabel(context, day),
                        style: Theme.of(context).textTheme.titleSmall),
                  ),
                  for (final e in groups[day]!)
                    Card(
                      child: ListTile(
                        dense: true,
                        leading: Icon(e.type == 'lock_period'
                            ? Icons.lock_outline
                            : e.type == 'call'
                                ? callIconFor(e.direction)
                                : Icons.sms_outlined),
                        title: Text(e.type == 'lock_period'
                            ? l10n.activityLockRow
                            : e.number == null
                                ? l10n.unknownNumber
                                : ltrIsolate(e.number!)),
                        subtitle: e.type == 'lock_period'
                            ? Text(l10n.activityLockRowDetail(_lockAttempts(e)))
                            : e.type == 'sms'
                                ? QuotedMessageText(_truncateSms(e.bodyPreview))
                                // Roadmap 4.5: a brand name, so the same text in both languages and no new
                                // Arabic to approve (#523 ruled the phone side; the screen has to match).
                                : (e.source == 'whatsapp'
                                    ? const Text('WhatsApp')
                                    : null),
                        trailing: e.type == 'call'
                            ? callDurationText(e, context)
                            : null,
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  String _dayLabel(BuildContext context, String key) {
    if (key == 'Unknown') return context.l10n.unknown;
    final d = DateTime.tryParse(key);
    if (d == null) return key;
    return formatDayHeader(d, context.localeName);
  }

  /// #830: the attempts a lock-period row carries; 0 when an older row has none.
  int _lockAttempts(ActivityEvent e) =>
      e.payload['attempts'] is int ? e.payload['attempts'] as int : 0;

  /// SMS previews are capped at 120 chars server-side; truncate defensively.
  String _truncateSms(String preview) =>
      preview.length > 120 ? '${preview.substring(0, 120)}…' : preview;
}

/// Section (c): trusted-contact allowlist chip editor; numbers are
/// normalized to digits before saving via narrow PATCH rules contactAllowlist.
class AllowlistSection extends ConsumerStatefulWidget {
  final String childId;
  final SocialDraft? draft;
  const AllowlistSection({super.key, required this.childId, this.draft});

  @override
  ConsumerState<AllowlistSection> createState() => _AllowlistSectionState();
}

class _AllowlistSectionState extends ConsumerState<AllowlistSection>
    with AutomaticKeepAliveClientMixin, ChildVisitGuard, _SocialDraftSection {
  @override
  SocialDraft? get pageDraft => widget.draft;
  bool get _saving => draft.savingTrusted;

  @override
  void didUpdateWidget(covariant AllowlistSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childId == widget.childId && oldWidget.draft == widget.draft) return;
    renewDraft();
    beginChildVisit();
  }

  void _retrySave(ChildVisit visit) {
    if (_saving || !isCurrentVisit(visit)) return;
    _save();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final childId = widget.childId;
    final loaded = ref.read(rulesProvider(childId));
    if (loaded.hasError || !loaded.hasValue) {
      // Nothing trustworthy to build the list on: read it again and let the parent decide.
      ref.invalidate(rulesProvider(childId));
      return;
    }
    var base = loaded.requireValue;
    final visit = visitFor(childId);
    final refreshSavedRules = savedRulesRefresher(visit);
    final unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'social');
    final api = ref.read(apiClientProvider).raw;
    final draft = this.draft;
    // A number that is still in the field is saved too, not dropped behind an "Allowlist saved" (#2550).
    draft.addNumber();
    final edits = draft.trustedChanges(base);
    if (edits.isEmpty) return;
    var saved = false;
    draft.sendTrusted(edits);
    try {
      late final Response<dynamic> answer;
      for (var attempt = 0;; attempt++) {
        // The server replaces the whole list, so the save names the version of the rules the list was built on.
        final version = socialMonitoringSelectionVersion(base);
        try {
          // Narrow PATCH of contactAllowlist only (#1856 / osra-security#157): never send a stale
          // full-ruleset snapshot that could overwrite another guardian's socialMonitoring or opt-out.
          answer = await api.patch('/v1/rules/$childId', data: {
            'contactAllowlist': draft.trustedList(base, edits),
            if (version != null) 'expectedRulesVersion': version,
          });
          break;
        } on DioException catch (e) {
          if (e.response?.statusCode != 409 || !isCurrentVisit(visit)) rethrow;
          ref.invalidate(rulesProvider(childId));
          final RuleSet fresh;
          try {
            fresh = await ref.read(rulesProvider(childId).future);
          } catch (_) {
            throw e;
          }
          // Any rule change moves the version, extra minutes included. When the trusted list itself is what the
          // parent saw, the same save still holds. When it is not, the parent sees the new list and taps again.
          if (attempt > 0 ||
              !isCurrentVisit(visit) ||
              !listEquals(fresh.contactAllowlist, base.contactAllowlist)) {
            rethrow;
          }
          base = fresh;
        }
      }
      refreshSavedRules();
      final stored = await storedAfter(api, childId, answer, 'contactAllowlist');
      saved = SocialDraft.trustedHolds(stored, edits);
      if (!isCurrentVisit(visit)) return saved ? null : unsaved.show();
      if (!saved) {
        showVisitNotice(showErrorSnackBar(context, l10n.saveFailedServer, onRetry: () => _retrySave(visit)));
        return;
      }
      try {
        await ref.read(rulesProvider(childId).future);
      } catch (_) {
        // The save went through; the section shows its own load error.
      }
      if (!isCurrentVisit(visit)) return;
      showVisitNotice(ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.allowlistSaved))));
    } on DioException catch (e) {
      if (!isCurrentVisit(visit)) return unsaved.show();
      showVisitNotice(showErrorSnackBar(
        context,
        saveErrorText(l10n, e),
        onRetry: () => _retrySave(visit),
      ));
    } finally {
      draft.endTrusted(saved: saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final rules = ref.watch(rulesProvider(widget.childId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.trustedContacts,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        Text(l10n.trustedContactsDesc,
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: AppSpace.sm),
        rules.when(
          loading: () => const Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorRetryView(
            message: friendlyErrorText(l10n, e, () => l10n.rulesLoadFailed),
            onRetry: () => ref.invalidate(rulesProvider(widget.childId)),
          ),
          data: (ruleSet) {
            final items = draft.trustedList(ruleSet);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (items.isNotEmpty)
                  Wrap(
                    spacing: AppSpace.sm,
                    runSpacing: AppSpace.xs,
                    children: [
                      for (final n in items)
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(n),
                          onDeleted: () => draft.chooseTrusted(n, false),
                        ),
                    ],
                  ),
                const SizedBox(height: AppSpace.sm),
                FittingLabel(
                  label: l10n.phoneNumberLabel,
                  iconsInField: 1,
                  builder: (context, label) => TextField(
                    controller: draft.number,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: label,
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: IconButton(
                          icon: const Icon(Icons.add),
                          tooltip: l10n.add,
                          onPressed: draft.addNumber),
                    ),
                    onSubmitted: (_) => draft.addNumber(),
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton(
                    key: const ValueKey('socialSaveAllowlist'),
                    onPressed: _saving || draft.trustedChanges(ruleSet).isEmpty ? null : _save,
                    child: Text(_saving ? l10n.saving : l10n.saveAllowlist),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

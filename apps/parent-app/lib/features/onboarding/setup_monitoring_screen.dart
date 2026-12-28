import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../l10n/l10n.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../rules/app_picker.dart' show AppIconBadge;
import '../social/call_text_list.dart';
import '../social/social_app_catalog.dart';
import '../social/social_screen.dart' show socialAppIcon;

/// Play decision 14 A (Karim, 2026-11-11) — **the parent chooses the monitored apps during setup.**
///
/// Before this step, message monitoring was on for every supported app unless a parent found the rules screen
/// later and turned one off. That is not a choice a data-safety form can describe as "optional", and the
/// Arabic consent card could not honestly say the parent opted in. So the choice is made here, with the
/// child's installed apps preselected and Select all available, and written with the same `socialMonitoring` map the rules and social
/// screens already edit — no new model, no second source of truth.
///
/// It is a self-contained step so the onboarding redesign (#557) can move it: one route, one file.
class SetupMonitoringScreen extends ConsumerStatefulWidget {
  /// The child being set up. Absent only if onboarding lost it, in which case the step is skipped.
  final String? childId;
  const SetupMonitoringScreen({super.key, this.childId});

  @override
  ConsumerState<SetupMonitoringScreen> createState() =>
      _SetupMonitoringScreenState();
}

class _SetupMonitoringScreenState extends ConsumerState<SetupMonitoringScreen>
    with ChildVisitGuard {
  final Set<String> _selected = <String>{};
  final Set<String> _userTouched = <String>{};
  String? _initializedForChildId;
  bool _selectionInitialized = false;
  bool _preInventoryRulesApplied = false;
  bool _xChoiceInitialized = false;
  bool _saving = false;

  /// #1372, OSRA Kids Full only. Both are null until the parent touches them: no answer is off, and the check of texts
  /// stays as the server has it.
  bool? _showCallTextList;
  bool? _checkTexts;
  String? _visitChildId;
  bool _hasVisitChild = false;

  void _syncChildVisit(String? childId) {
    if (_hasVisitChild && _visitChildId == childId) return;
    final changedChild = _hasVisitChild;
    _hasVisitChild = true;
    _visitChildId = childId;
    if (!changedChild) return;
    _saving = false;
    _showCallTextList = null;
    _checkTexts = null;
    beginChildVisit();
  }

  bool _isCurrentSave(ChildVisit visit) =>
      isCurrentVisit(visit) && _resolveChildId(watch: false) == visit.childId;

  void _retryFinish(ChildVisit visit) {
    if (_saving || !_isCurrentSave(visit)) return;
    _finish();
  }

  bool _hasInventory(InstalledAppsReport report) =>
      report.reportedAt != null || report.apps.isNotEmpty;

  String? _resolveChildId({required bool watch}) {
    if (widget.childId != null && widget.childId!.isNotEmpty) {
      return widget.childId;
    }
    return watch
        ? ref.watch(onboardingProvider).childId
        : ref.read(onboardingProvider).childId;
  }

  void _applyNoChildDefaults() {
    if (_selectionInitialized && _initializedForChildId == null) return;
    _selectionInitialized = true;
    _initializedForChildId = null;
    for (final app in kSocialApps) {
      if (!_userTouched.contains(app.appKey)) _selected.add(app.appKey);
    }
  }

  void _applyInstalled(String childId, InstalledAppsReport report) {
    if (_selectionInitialized && _initializedForChildId == childId) return;
    if (_initializedForChildId != null && _initializedForChildId != childId) {
      _userTouched.clear();
      _selected.clear();
    }
    _selectionInitialized = true;
    _initializedForChildId = childId;
    _preInventoryRulesApplied = false;
    _xChoiceInitialized = false;
    if (_hasInventory(report)) {
      _selected.removeWhere((k) => !_userTouched.contains(k));
      for (final key in installedSocialAppsByKey(report).keys) {
        if (!_userTouched.contains(key)) _selected.add(key);
      }
    } else {
      // #1156: a newly paired phone may not have uploaded an app inventory yet.
      // Keep the server defaults ON per app (#1142/#1155) so Continue never
      // writes an all-false map.
      for (final app in kSocialApps) {
        if (!_userTouched.contains(app.appKey)) _selected.add(app.appKey);
      }
    }
  }

  void _applyRules(RuleSet ruleSet, InstalledAppsReport report) {
    if (!_hasInventory(report)) {
      if (_preInventoryRulesApplied) return;
      if (ruleSet.socialMonitoring.isEmpty) return;
      _preInventoryRulesApplied = true;
      for (final app in kSocialApps) {
        if (_userTouched.contains(app.appKey)) continue;
        if (socialMonitoringEnabled(ruleSet.socialMonitoring, app.appKey)) {
          _selected.add(app.appKey);
        } else {
          _selected.remove(app.appKey);
        }
      }
      return;
    }
    if (_xChoiceInitialized) return;
    if (ruleSet.socialMonitoringOrigin == 'seeded') return;
    if (ruleSet.socialMonitoringOrigin == 'submitted' ||
        ruleSet.socialMonitoringOrigin == 'unknown') {
      for (final app in kSocialApps) {
        if (_userTouched.contains(app.appKey)) continue;
        if (socialMonitoringEnabled(ruleSet.socialMonitoring, app.appKey)) {
          _selected.add(app.appKey);
        } else {
          _selected.remove(app.appKey);
        }
      }
      _xChoiceInitialized = true;
      return;
    }
    if (!ruleSet.socialMonitoring.containsKey('twitter') &&
        !ruleSet.socialMonitoring.containsKey('x')) {
      return;
    }
    if (ruleSet.socialMonitoringOrigin == null) {
      // Older API compatibility: retain the previous map-shape heuristic only when provenance is absent.
      final storedKeys = ruleSet.socialMonitoring.keys.toSet();
      final catalogKeys = kSocialApps.map((app) => app.appKey).toSet();
      final legacyKeys = catalogKeys.difference({'facebook_lite'});
      final allTrue = ruleSet.socialMonitoring.entries.every((e) => e.value || e.key == kCallTextListKey);
      final coversCatalog = storedKeys.containsAll(catalogKeys);
      final coversLegacy = storedKeys.containsAll(legacyKeys) && !storedKeys.contains('facebook_lite');
      final isUniformDefault = allTrue && (coversCatalog || coversLegacy);
      if (isUniformDefault && !installedSocialAppsByKey(report).containsKey('twitter')) {
        return;
      }
    }
    _xChoiceInitialized = true;
    if (_userTouched.contains('twitter')) return;
    if (socialMonitoringEnabled(ruleSet.socialMonitoring, 'twitter')) {
      _selected.add('twitter');
    } else {
      _selected.remove('twitter');
    }
  }

  void _setSelected(String appKey, bool selected) {
    setState(() {
      _userTouched.add(appKey);
      if (appKey == 'twitter') _xChoiceInitialized = true;
      if (selected) {
        _selected.add(appKey);
      } else {
        _selected.remove(appKey);
      }
    });
  }

  Widget _appTile(SocialAppInfo app, InstalledApp? installed) {
    final l10n = context.l10n;
    final selected = _selected.contains(app.appKey);
    return CheckboxListTile(
      key: ValueKey('setupMonitoring_${app.appKey}'),
      value: selected,
      horizontalTitleGap: AppSpace.sm,
      title: isLargeText(context)
          ? WholeWordText(app.label)
          : Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: WholeWordText(app.appKey == 'youtube'
          ? l10n.socialCommentsAndChats
          : selected
              ? l10n.socialChecking
              : l10n.socialOff),
      secondary: installed == null
          ? Icon(socialAppIcon(app.appKey))
          : AppIconBadge(app: installed, size: 32),
      onChanged: _saving ? null : (on) => _setSelected(app.appKey, on == true),
    );
  }

  Widget _textMessagesTile(RuleSet rules) {
    final l10n = context.l10n;
    final unreadable = _checkTexts == null && rules.unreadableSwitches.contains(kTextMessagesKey);
    final on = _checkTexts ?? socialMonitoringEnabled(rules.socialMonitoring, kTextMessagesKey);
    return CheckboxListTile(
      key: const ValueKey('setupMonitoring_sms'),
      tristate: unreadable,
      value: unreadable ? null : on,
      horizontalTitleGap: AppSpace.sm,
      title: WholeWordText(l10n.socialTextMessages),
      subtitle: WholeWordText(unreadable ? l10n.unknown : on ? l10n.socialChecking : l10n.socialOff),
      secondary: SizedBox(width: 32, child: Icon(socialAppIcon(kTextMessagesKey))),
      onChanged: _saving ? null : (_) => setState(() => _checkTexts = unreadable || !on),
    );
  }

  Widget _appList(InstalledAppsReport report, String? childId, RuleSet? fullRules) {
    final l10n = context.l10n;
    final textMessages = fullRules != null && fullRules.textCheckAvailable;
    final hasInventory = _hasInventory(report);
    final installed = installedSocialAppsByKey(report);
    final present = hasInventory
        ? sortedSocialApps(
            kSocialApps.where((app) => installed.containsKey(app.appKey)))
        : sortedSocialApps(kSocialApps);
    final absent = hasInventory
        ? sortedSocialApps(
            kSocialApps.where((app) => !installed.containsKey(app.appKey)))
        : const <SocialAppInfo>[];
    final child = ref
        .read(familyProvider)
        .valueOrNull
        ?.children
        .where((c) => c.id == childId)
        .firstOrNull;
    return Column(
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            key: const ValueKey('setupMonitoringSelectAll'),
            onPressed: _saving
                ? null
                : () => setState(() {
                      _preInventoryRulesApplied = true;
                      _xChoiceInitialized = true;
                      for (final app in kSocialApps) {
                        _userTouched.add(app.appKey);
                        _selected.add(app.appKey);
                      }
                      if (textMessages) _checkTexts = true;
                    }),
            icon: const Icon(Icons.select_all),
            label: Text(l10n.selectAll),
          ),
        ),
        if (textMessages) _textMessagesTile(fullRules),
        for (final app in present) _appTile(app, installed[app.appKey]),
        if (absent.isNotEmpty)
          ExpansionTile(
            key: const ValueKey('setupMonitoringNotInstalledGroup'),
            title: Text(l10n.socialNotOnChildPhone(
                isRtlLanguageCode(context.localeName)
                    ? '\u{2068}${child?.displayName ?? l10n.unknown}\u{2069}'
                    : child?.displayName ?? l10n.unknown,
                absent.length)),
            children: [for (final app in absent) _appTile(app, null)],
          ),
      ],
    );
  }

  /// #1856 / #1882 (#1882#7700893926, #1903#7701771547): for a real child, require fresh
  /// (non-loading, non-refreshing, non-error) rules whose returned `childId` strictly equals the
  /// selected `childId` before disclosing ON/OFF or enabling Continue. Missing, empty, or mismatched
  /// `childId` values and stale data carried by Riverpod during a refresh never count as fresh.
  bool _hasFreshRulesForChild(String? childId, AsyncValue<RuleSet>? rules) {
    if (childId == null) return true;
    if (rules == null) return false;
    if (rules.isLoading || rules.isRefreshing || rules.hasError || !rules.hasValue) {
      return false;
    }
    return rules.requireValue.childId == childId;
  }

  /// Read-only setup disclosure for `socialMonitoring.in_app_search` (#617#7690680184, #1882#7700893926).
  /// Shown above the social app checkboxes and strictly separate from app selection and the PATCH body.
  /// Never infers ON while rules are loading, refreshing with stale data, or errored.
  Widget _inAppSearchDisclosure(String childId, AsyncValue<RuleSet>? rules) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final isFresh = _hasFreshRulesForChild(childId, rules);

    if (isFresh) {
      final searchOn = inAppSearchEnabled(rules!.requireValue.socialMonitoring);
      final large = isLargeText(context);
      final state = Text(
        searchOn ? l10n.socialChecking : l10n.socialOff,
        key: const ValueKey('setupMonitoringInAppSearchState'),
        style: theme.textTheme.labelMedium?.copyWith(
          color: searchOn ? context.tokens.primary : context.tokens.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      );
      return Card(
        key: const ValueKey('setupMonitoringInAppSearchDisclosure'),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.search, size: 18),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      l10n.socialInAppSearchTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (!large) ...[const SizedBox(width: AppSpace.sm), state],
                ],
              ),
              // Beside the title it runs off a narrow phone at the largest text.
              if (large) state,
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.socialInAppSearchDesc,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                searchOn
                    ? l10n.setupMonitoringInAppSearchOnNote
                    : l10n.setupMonitoringInAppSearchOffNote,
                key: const ValueKey('setupMonitoringInAppSearchNote'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: context.tokens.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Settled non-fresh response: either a transport/HTTP error or a completed payload with a
    // missing, empty, or mismatched childId (#1903#7701771547). Always route through recoverable Retry.
    if (rules != null && !rules.isLoading && !rules.isRefreshing) {
      return Card(
        key: const ValueKey('setupMonitoringInAppSearchDisclosure'),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.search, size: 18),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      l10n.socialInAppSearchTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.setupMonitoringInAppSearchLoadFailed,
                key: const ValueKey('setupMonitoringInAppSearchError'),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: AppSpace.xs),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: const ValueKey('setupMonitoringInAppSearchRetry'),
                  onPressed: () => ref.invalidate(rulesProvider(childId)),
                  child: Text(l10n.retry),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      key: const ValueKey('setupMonitoringInAppSearchDisclosure'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.search, size: 18),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    l10n.socialInAppSearchTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              l10n.setupMonitoringInAppSearchLoading,
              key: const ValueKey('setupMonitoringInAppSearchLoading'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.tokens.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _finish() async {
    final l10n = context.l10n;
    final childId = _resolveChildId(watch: false);
    // Nothing to write without a child: the step must not block onboarding on a state we cannot fix here.
    if (childId == null) {
      ref.read(onboardingProvider.notifier).monitoringFinished();
      GoRouter.maybeOf(context)?.go('/setup/done');
      return;
    }
    // F1 (#1591): never PATCH an uninitialized empty selection while inventory is loading or errored.
    if (!_selectionInitialized || _initializedForChildId != childId) return;
    // #1856 / #1882 (#1882#7700893926): never finish before fresh rules for this child have loaded
    // so the parent cannot bypass the search-setting disclosure.
    if (!_hasFreshRulesForChild(childId, ref.read(rulesProvider(childId)))) {
      return;
    }
    final selectionVersion = socialMonitoringSelectionVersion(
      ref.read(rulesProvider(childId)).requireValue,
    );
    final visit = visitFor(childId);
    final refreshSavedRules = savedRulesRefresher(visit);
    var unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'social');
    // The switch for calls and texts is on the child's Overview.
    final unsavedCallTextList = UnsavedChildNotice.of(context, childId: childId);
    setState(() => _saving = true);
    try {
      // **PATCH, and only this screen's key.** A PUT of a locally-built `RuleSet` would replace fields this
      // screen never read — for a child paired one screen ago `rulesProvider` is still loading, so the body
      // would carry `const RuleSet()` and wipe the server's defaults: 13 blocked web categories and the
      // 300-minute weekend limit (#587 review). The PATCH route merges server-side, so the parent's other
      // settings are untouched.
      await ref.read(apiClientProvider).raw.patch('/v1/rules/$childId', data: {
        // The server replaces the whole map, so every app this build knows is sent, ticked or not.
        'socialMonitoring': {
          for (final a in kSocialApps) a.appKey: _selected.contains(a.appKey),
          if (_checkTexts != null) kTextMessagesKey: _checkTexts,
        },
        if (selectionVersion != null) 'expectedRulesVersion': selectionVersion,
        if (selectionVersion != null) 'socialMonitoringSelection': true,
      });
      final showCallTextList = _showCallTextList;
      if (showCallTextList != null) {
        // The next try needs the rules as they are after the save above.
        refreshSavedRules();
        unsaved = unsavedCallTextList;
        if (!_isCurrentSave(visit)) return unsaved.show();
        await saveCallTextList(ref.read(apiClientProvider).raw, childId, show: showCallTextList);
      }
      refreshSavedRules();
      if (!_isCurrentSave(visit)) return;
      ref.read(onboardingProvider.notifier).monitoringFinished();
      GoRouter.maybeOf(context)?.go('/setup/done');
    } catch (e) {
      if (!_isCurrentSave(visit)) return unsaved.show();
      if (e is DioException && e.response?.statusCode == 409) {
        _preInventoryRulesApplied = false;
        _xChoiceInitialized = false;
        ref.invalidate(rulesProvider(childId));
        try {
          await ref.read(rulesProvider(childId).future);
        } catch (_) {
          // The recoverable error view keeps Continue disabled until a later reload succeeds.
        }
        if (!_isCurrentSave(visit)) return unsaved.show();
      }
      showVisitNotice(showErrorSnackBar(
        context,
        saveErrorText(l10n, e),
        onRetry: () => _retryFinish(visit),
      ));
    } finally {
      if (_isCurrentSave(visit)) {
        setState(() => _saving = false);
      }
    }
  }

  void _backToPair() {
    ref.read(onboardingProvider.notifier).backToPairing();
    GoRouter.maybeOf(context)?.go('/setup/pair');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final childId = _resolveChildId(watch: true);
    _syncChildVisit(childId);
    final inventory =
        childId == null ? null : ref.watch(installedAppsProvider(childId));
    final rules = childId == null ? null : ref.watch(rulesProvider(childId));
    final hasFreshRules = _hasFreshRulesForChild(childId, rules);
    if (inventory == null) {
      _applyNoChildDefaults();
    } else if (inventory.hasValue) {
      final report = inventory.requireValue;
      _applyInstalled(childId!, report);
      if (hasFreshRules) {
        rules?.whenData((ruleSet) => _applyRules(ruleSet, report));
      }
    }
    final devices = childId == null
        ? const <Device>[]
        : ref.watch(familyProvider).valueOrNull?.devicesFor(childId) ?? const <Device>[];
    final fullRules =
        childId != null && hasFreshRules && hasFullEdition(devices) ? rules?.valueOrNull : null;
    final canContinue =
        !_saving && (inventory == null || inventory.hasValue) && hasFreshRules;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) _backToPair();
      },
      child: Scaffold(
      appBar: fittingAppBar(
        context,
        title: l10n.setupMonitoringAppBarTitle,
        leading: BackButton(
          onPressed: _saving ? null : _backToPair,
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          Text(l10n.setupMonitoringTitle,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpace.sm),
          Text(l10n.setupMonitoringIntro,
              style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: AppSpace.sm),
          // The consent sentence: what monitoring means, in the numbers §5 of the data-safety answers states.
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.md),
              child: Text(l10n.setupMonitoringConsent,
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
          if (childId != null) ...[
            const SizedBox(height: AppSpace.sm),
            _inAppSearchDisclosure(childId, rules),
          ],
          if (fullRules != null && fullRules.callTextListAvailable) ...[
            const SizedBox(height: AppSpace.lg),
            CallTextListQuestion(
              show: _showCallTextList ?? callTextListAnswer(fullRules),
              textCheckAvailable: fullRules.textCheckAvailable,
              onChanged: _saving ? null : (v) => setState(() => _showCallTextList = v),
            ),
          ],
          const SizedBox(height: AppSpace.sm),
          if (inventory == null)
            _appList(const InstalledAppsReport(), childId, null)
          else
            inventory.when(
              loading: () => const Padding(
                  padding: EdgeInsets.all(AppSpace.lg),
                  child: Center(child: CircularProgressIndicator())),
              error: (e, _) => ErrorRetryView(
                message: friendlyErrorText(
                    l10n, e, () => l10n.installedAppsLoadFailed),
                onRetry: () => ref.invalidate(installedAppsProvider(childId!)),
              ),
              data: (report) => _appList(report, childId, fullRules),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: FilledButton(
            key: const ValueKey('setupMonitoringContinue'),
            onPressed: canContinue ? _finish : null,
            child: _saving
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Text(l10n.setupMonitoringContinue),
          ),
        ),
      ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/limit_duration.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../providers/rules_save.dart';
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../rules/app_picker.dart' show AppIconBadge;
import '../rules/rules_freshness.dart';

/// Karim, 23 Nov: "blocking and unblocking apps is a stupid flow and lacks any app icons".
///
/// The Apps tab lists every app on the child's phone, with its own icon and name (never a package id),
/// and one switch per app: on is allowed, off is blocked. A change saves at once and offers Undo.
/// Tapping a row opens the choices for that app: allow, block, or a daily time limit.
/// Apps the phone needs for calls and safety show "Always allowed" and have no switch.
class ChildAppsList extends ConsumerStatefulWidget {
  final String childId;
  final RuleSet ruleSet;
  final InstalledAppsReport report;

  /// Lines under a row for an app a bedtime, school or routine window is blocking right now (#456).
  final Widget? Function(String packageId)? windowNote;

  /// Opens the curated insight sheet for an app (Feature #12).
  final void Function(String packageId)? onInsight;

  const ChildAppsList({
    super.key,
    required this.childId,
    required this.ruleSet,
    required this.report,
    this.windowNote,
    this.onInsight,
  });

  @override
  ConsumerState<ChildAppsList> createState() => _ChildAppsListState();
}

enum AppsFilter { all, blocked, limited }

/// An app's daily limit in full words: "30 minutes", "1 hour", "1 hour and 30 minutes" (#1557).
String formatAppLimit(AppLocalizations l10n, int minutes) => formatLimitDuration(l10n, minutes);

/// Daily limits offered in an app's sheet, in minutes.
const kAppLimitChoices = [15, 30, 60, 120];

/// Feature switch for UX Final Decisions **P-09** (#1179). Enable with
/// `--dart-define=OSRA_UX_P09=true`, or override [p09AppsEnabledProvider] in tests. When it is false the
/// list keeps the switch row and the choice sheet it shipped with, so a screen can be turned off on the
/// morning of a test without a revert.
const bool kEnableUxP09Apps = bool.fromEnvironment(
  'OSRA_UX_P09',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p09AppsEnabledProvider = Provider<bool>((ref) => kEnableUxP09Apps);

class _ChildAppsListState extends ConsumerState<ChildAppsList> with ChildVisitGuard {
  final _search = TextEditingController();
  AppsFilter _filter = AppsFilter.all;

  /// Rules the parent just changed, shown at once while the save is in flight (and kept if it fails
  /// until the snackbar says so). Cleared when the saved rules come back.
  /// After a save they are what the server stored, so the next change starts from there.
  RuleSet? _optimistic;

  /// The version the server holds at least since the last save.
  int? _savedVersion;
  /// #1532: snapshot of `widget.ruleSet` when `_optimistic` was installed so a
  /// rule refresh that lands while `_saving == true` still clears `_optimistic`
  /// once the save completes instead of leaving stale optimistic state pinned.
  RuleSet? _optimisticBase;
  bool _saving = false;

  /// P-09: the app whose change the server has just taken ("Sent to phone"). It stays until the child's phone
  /// reports the new rules version, so the line means "on its way to the phone", never "applied".
  String? _sentTo;

  @override
  void didUpdateWidget(ChildAppsList old) {
    super.didUpdateWidget(old);
    if (!identical(old.ruleSet, widget.ruleSet) && !_saving) _useLoaded();
  }

  /// Goes over to the rules that were loaded, unless they are older than what the last save stored.
  void _useLoaded() {
    if (rulesAreOlder(widget.ruleSet, _savedVersion)) return;
    _optimistic = null;
    _optimisticBase = null;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<AppRule> get _rules => (_optimistic ?? widget.ruleSet).appRules;

  AppRule? _ruleFor(String packageId) => _rules.where((r) => r.packageId == packageId).firstOrNull;

  /// Replace (or remove, for allow) the rule for one app and save it. `allow` removes the rule, so an
  /// allowed app has no row in the rule set; that is what "allowed" means on the phone.
  Future<void> _setAction(InstalledApp app, String action, {int? minutes}) => _save(
        app,
        action == 'allow'
            ? null
            : AppRule(packageId: app.packageId, appName: app.label, action: action, dailyLimitMinutes: minutes),
      );

  /// Saves [rule] as this app's whole rule (null removes it). Undo puts back the **exact** previous rule
  /// object, so an explicit "Always allowed" (`action: allow`) comes back as itself, not as "no rule"
  /// (Codex on #1008: that would quietly put the app back under bedtime and school hours).
  ///
  /// One save at a time (Codex, osra-security#71): while a save is in flight every rule-edit entry point
  /// (switch, row, sheet, Undo) is inert, so a second edit can't be built on rules the server hasn't
  /// confirmed. Interaction resumes when the save succeeds or fails.
  ///
  /// [undoOf] is the rules that Undo takes back one app from: if another parent changed that app since, their
  /// choice stays and the page says so.
  /// With it comes [alwaysAllowed]: whether the app stood on "always allowed" before the block or limit.
  Future<void> _save(InstalledApp app, AppRule? rule, {RuleSet? undoOf, bool alwaysAllowed = false}) async {
    if (_saving || !mounted) return;
    final l10n = context.l10n;
    final before = _optimistic ?? widget.ruleSet;
    final container = ProviderScope.containerOf(context, listen: false);
    final childId = widget.childId;
    final visit = visitFor(childId);
    final unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'rules');
    setState(() {
      _optimistic = withAppRule(before, app.packageId, rule, alwaysAllowed: alwaysAllowed);
      _optimisticBase = widget.ruleSet;
      _saving = true;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await saveRulesChange(
        container.read(apiClientProvider).raw,
        childId,
        base: undoOf ?? before,
        change: (rules) => withAppRule(rules, app.packageId, rule, alwaysAllowed: alwaysAllowed),
        isCurrent: () => isCurrentVisit(visit),
      );
      container.invalidate(rulesProvider(childId));
      // Issue #475: the family snapshot carries the rules version the "applied on the phone" line compares.
      container.invalidate(familyProvider);
      // Issue #1439: unblocking an app clears its auto-blocked websites server-side; refresh cached
      // report/web-filter providers so blocked-site lists drop the unblocked app's domains immediately.
      container.invalidate(reportSummaryProvider);
      container.invalidate(childInsightsProvider);
      container.invalidate(webHistoryProvider);
      if (!mounted) return;
      setState(() {
        _optimistic = result.rules;
        _savedVersion = result.version;
        _sentTo = app.packageId;
      });
      final text = switch (rule?.action) {
        'block' => l10n.appBlockedNamedSnack(app.label),
        'time_limit' => l10n.appLimitSnack(app.label, formatAppLimit(l10n, rule?.dailyLimitMinutes ?? 0)),
        _ => l10n.appAllowedSnack(app.label),
      };
      final previous = before.appRules.where((r) => r.packageId == app.packageId).firstOrNull;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(
        content: Text(text),
        // #1220: a rule snackbar leaves on its own clock. `persist` defaults to
        // true whenever an action exists, so Undo alone would keep it on screen
        // until the parent leaves the tab; both lines are needed.
        duration: const Duration(seconds: 4),
        persist: false,
        action: undoOf == null
            ? SnackBarAction(
                label: l10n.undo,
                onPressed: () => _save(
                  app,
                  previous,
                  undoOf: result.rules,
                  alwaysAllowed: before.alwaysAllowedApps.contains(app.packageId),
                ),
              )
            : null,
      ));
    } catch (e) {
      if (!isCurrentVisit(visit)) return unsaved.show();
      final conflict = e is RulesConflict;
      if (conflict) container.invalidate(rulesProvider(childId));
      setState(() {
        _optimistic = e is RulesConflict ? e.newest : before;
        _optimisticBase = null;
        _sentTo = null;
      });
      messenger.showSnackBar(SnackBar(
        content: Text(conflict ? l10n.rulesChangedTogether : friendlyErrorText(l10n, e, () => l10n.saveFailed)),
        duration: Duration(seconds: conflict ? 8 : 4),
      ));
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          if (_optimisticBase != null && !identical(_optimisticBase, widget.ruleSet)) _useLoaded();
        });
      }
    }
  }

  /// P-09: the Limit word opens this sheet directly, so a daily limit is one tap and a number, never a
  /// menu of three actions with the limit hidden inside it.
  Future<void> _openLimitSheet(InstalledApp app, {int? currentMinutes}) async {
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  leading: AppIconBadge(app: app, size: 40),
                  title: Text(app.label, style: theme.textTheme.titleMedium),
                  subtitle: Text(l10n.appActionTimeLimit),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
                  child: Wrap(
                    spacing: AppSpace.sm,
                    runSpacing: AppSpace.sm,
                    children: [
                      for (final m in kAppLimitChoices)
                        ChoiceChip(
                          key: ValueKey('appSheetLimit-$m'),
                          label: Text(formatAppLimit(l10n, m)),
                          selected: currentMinutes == m,
                          onSelected: (_) {
                            Navigator.of(ctx).pop();
                            _setAction(app, 'time_limit', minutes: m);
                          },
                        ),
                    ],
                  ),
                ),
                if (widget.onInsight != null)
                  ListTile(
                    key: const ValueKey('appSheetInsight'),
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.appAboutThisApp),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      widget.onInsight!(app.packageId);
                    },
                  ),
                const SizedBox(height: AppSpace.sm),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final query = _search.text.trim().toLowerCase();

    // Every reported app, plus any app that has a rule but is no longer reported (so a block stays visible).
    final byPackage = {for (final a in widget.report.apps) a.packageId: a};
    for (final r in _rules) {
      byPackage.putIfAbsent(
        r.packageId,
        () => InstalledApp(
            packageId: r.packageId, label: r.appName == r.packageId ? l10n.appNoLongerInstalled : r.appName),
      );
    }
    final apps = byPackage.values.toList()..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    final blockedCount = _rules.where((r) => r.action == 'block').length;
    final limitedCount = _rules.where((r) => r.action == 'time_limit').length;
    // P-09's "Sent to phone" is only truthful while the child's phone has not reported the new rules version;
    // the same signal the rules banner uses (#475/#1157), so the line clears itself when the phone applies them.
    final family = ref.watch(familyProvider).valueOrNull;
    final child = family?.children.where((c) => c.id == widget.childId).firstOrNull;
    // P-09 ships behind its own switch: off restores the switch row and the choice sheet this list had.
    final uxP09 = ref.watch(p09AppsEnabledProvider);
    final rulesOnTheirWay = family != null &&
        child != null &&
        rulesFreshness(child, hasPairedDevice: family.devicesFor(widget.childId).isNotEmpty) !=
            RulesFreshness.current;
    final shown = [
      for (final a in apps)
        if ((query.isEmpty || a.label.toLowerCase().contains(query)) &&
            switch (_filter) {
              AppsFilter.all => true,
              AppsFilter.blocked => _ruleFor(a.packageId)?.action == 'block',
              AppsFilter.limited => _ruleFor(a.packageId)?.action == 'time_limit',
            })
          a,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('appsSearch'),
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: l10n.searchApps,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.sm,
          children: [
            ChoiceChip(
              key: const ValueKey('appsFilterAll'),
              label: Text(l10n.appsFilterAll(apps.length)),
              selected: _filter == AppsFilter.all,
              onSelected: (_) => setState(() => _filter = AppsFilter.all),
            ),
            ChoiceChip(
              key: const ValueKey('appsFilterBlocked'),
              label: Text(l10n.appsFilterBlocked(blockedCount)),
              selected: _filter == AppsFilter.blocked,
              onSelected: (_) => setState(() => _filter = AppsFilter.blocked),
            ),
            ChoiceChip(
              key: const ValueKey('appsFilterLimited'),
              label: Text(l10n.appsFilterLimited(limitedCount), softWrap: true, maxLines: 2),
              selected: _filter == AppsFilter.limited,
              onSelected: (_) => setState(() => _filter = AppsFilter.limited),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
            child: Center(child: Text(l10n.appsNoMatch, key: const ValueKey('appsNoMatch'))),
          ),
        for (final app in shown)
          uxP09
              ? _row(context, app, theme, rulesOnTheirWay: rulesOnTheirWay)
              : _legacyRow(context, app, theme),
      ],
    );
  }

  /// P-09 (`#1179`, Bureau row): **Allow / Time limit / Block in words on every row**, never a bare switch,
  /// with the current choice filled in. The three words stack under the app name when the row is narrow or the
  /// text is large (Fix 11), so a 320 px / 200 % screen never clips a label. Undo stays on the snackbar and
  /// "Sent to phone" appears on the row that was just saved, until the child's phone reports the new rules.
  Widget _row(BuildContext context, InstalledApp app, ThemeData theme, {required bool rulesOnTheirWay}) {
    final l10n = context.l10n;
    final rule = _ruleFor(app.packageId);
    final essential = app.essential == true;
    final action = rule?.action ?? 'allow';
    final note = widget.windowNote?.call(app.packageId);
    final stateColor = switch (action) {
      'block' => theme.colorScheme.error,
      'time_limit' => context.tokens.severityWarningText,
      _ => theme.colorScheme.onSurfaceVariant,
    };
    final stateText = essential
        ? l10n.alwaysAllowed
        : switch (action) {
            'block' => l10n.appStateBlocked,
            'time_limit' => l10n.appStateLimit(formatAppLimit(l10n, rule?.dailyLimitMinutes ?? 0)),
            _ => l10n.appStateAllowed,
          };

    final head = Row(
      children: [
        Opacity(opacity: action == 'block' ? 0.45 : 1, child: AppIconBadge(app: app, size: 40)),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(app.label,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
              Text(stateText,
                  key: ValueKey('appState-${app.packageId}'),
                  style: theme.textTheme.bodySmall?.copyWith(color: stateColor)),
              if (note != null) note,
              if (_sentTo == app.packageId && rulesOnTheirWay)
                Text(l10n.appsSentToPhone,
                    key: ValueKey('appSentTo-${app.packageId}'),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary)),
            ],
          ),
        ),
      ],
    );

    final controls = essential
        ? Icon(Icons.lock_outline, size: 20, color: theme.colorScheme.onSurfaceVariant)
        : Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xxs,
            children: [
              for (final choice in const ['allow', 'time_limit', 'block'])
                _AppActionWord(
                  buttonKey: ValueKey('appAction-$choice-${app.packageId}'),
                  label: switch (choice) {
                    'block' => l10n.appActionBlock,
                    'time_limit' => l10n.appActionTimeLimit,
                    _ => l10n.appActionAllow,
                  },
                  selected: action == choice,
                  onPressed: _saving
                      ? null
                      : () {
                          if (choice == 'time_limit') {
                            _openLimitSheet(app, currentMinutes: rule?.dailyLimitMinutes);
                          } else {
                            _setAction(app, choice);
                          }
                        },
                ),
            ],
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Fix 11: at 320 px, or once the text is scaled, the three words need the full width of the row.
        final narrow = constraints.maxWidth < 380 || MediaQuery.textScalerOf(context).scale(14) > 16;
        return Semantics(
          button: !essential && widget.onInsight != null,
          child: InkWell(
            key: ValueKey('appRow-${app.packageId}'),
            onTap: essential || widget.onInsight == null ? null : () => widget.onInsight!(app.packageId),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: narrow
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [head, const SizedBox(height: AppSpace.xs), controls],
                    )
                  : Row(
                      children: [
                        Expanded(child: head),
                        const SizedBox(width: AppSpace.sm),
                        controls,
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openLegacySheet(InstalledApp app) async {
    final l10n = context.l10n;
    final rule = _ruleFor(app.packageId);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        Widget choice(String key, IconData icon, String label, bool selected, VoidCallback onTap) => ListTile(
              key: ValueKey(key),
              leading: Icon(icon),
              title: Text(label),
              trailing: selected ? Icon(Icons.check, color: theme.colorScheme.primary) : null,
              onTap: () {
                Navigator.of(ctx).pop();
                onTap();
              },
            );
        final action = rule?.action ?? 'allow';
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  leading: AppIconBadge(app: app, size: 40),
                  title: Text(app.label, style: theme.textTheme.titleMedium),
                ),
                const Divider(height: 1),
                choice('appSheetAllow', Icons.check_circle_outline, l10n.appActionAllow, action == 'allow',
                    () => _setAction(app, 'allow')),
                choice('appSheetBlock', Icons.block, l10n.appActionBlock, action == 'block',
                    () => _setAction(app, 'block')),
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.lg, 0),
                  child: Text(l10n.appActionTimeLimit, style: theme.textTheme.titleSmall),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
                  child: Wrap(
                    spacing: AppSpace.sm,
                    runSpacing: AppSpace.sm,
                    children: [
                      for (final m in kAppLimitChoices)
                        ChoiceChip(
                          key: ValueKey('appSheetLimit-$m'),
                          label: Text(formatAppLimit(l10n, m)),
                          selected: action == 'time_limit' && rule?.dailyLimitMinutes == m,
                          onSelected: (_) {
                            Navigator.of(ctx).pop();
                            _setAction(app, 'time_limit', minutes: m);
                          },
                        ),
                    ],
                  ),
                ),
                if (widget.onInsight != null)
                  ListTile(
                    key: const ValueKey('appSheetInsight'),
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.appAboutThisApp),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      widget.onInsight!(app.packageId);
                    },
                  ),
                const SizedBox(height: AppSpace.sm),
              ],
            ),
          ),
        );
      },
    );
  }


  Widget _legacyRow(BuildContext context, InstalledApp app, ThemeData theme) {
    final l10n = context.l10n;
    final rule = _ruleFor(app.packageId);
    final essential = app.essential == true;
    final action = rule?.action ?? 'allow';
    final (String state, Color? color) = essential
        ? (l10n.alwaysAllowed, theme.colorScheme.onSurfaceVariant)
        : switch (action) {
            'block' => (l10n.appStateBlocked, theme.colorScheme.error),
            'time_limit' => (
                l10n.appStateLimit(formatAppLimit(l10n, rule?.dailyLimitMinutes ?? 0)),
                context.tokens.severityWarningText
              ),
            _ => (l10n.appStateAllowed, theme.colorScheme.onSurfaceVariant),
          };
    final note = widget.windowNote?.call(app.packageId);
    return ListTile(
      key: ValueKey('appRow-${app.packageId}'),
      contentPadding: EdgeInsets.zero,
      leading: Opacity(opacity: action == 'block' ? 0.45 : 1, child: AppIconBadge(app: app, size: 40)),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(state,
              key: ValueKey('appState-${app.packageId}'), style: theme.textTheme.bodySmall?.copyWith(color: color)),
          if (note != null) note,
        ],
      ),
      trailing: essential
          ? Icon(Icons.lock_outline, size: 20, color: theme.colorScheme.onSurfaceVariant)
          : Switch(
              key: ValueKey('appSwitch-${app.packageId}'),
              value: action != 'block',
              onChanged: _saving ? null : (allowed) => _setAction(app, allowed ? 'allow' : 'block'),
            ),
      enabled: !_saving || essential,
      onTap: essential || _saving ? null : () => _openLegacySheet(app),
    );
  }
}

/// One of the three words on an app row. The chosen one is filled, the others are plain text buttons, so the
/// row states its own state instead of hiding it in a switch.
class _AppActionWord extends StatelessWidget {
  final Key buttonKey;
  final String label;
  final bool selected;
  final VoidCallback? onPressed;

  const _AppActionWord({
    required this.buttonKey,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: selected
          ? FilledButton.tonal(key: buttonKey, onPressed: onPressed, child: Text(label))
          : TextButton(key: buttonKey, onPressed: onPressed, child: Text(label)),
    );
  }
}

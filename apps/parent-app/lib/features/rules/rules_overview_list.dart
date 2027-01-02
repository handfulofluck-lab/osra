import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/limit_duration.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../reports/insights_v2_view.dart' show isFiniteDailyLimit;
import 'optional_categories.dart';
import 'screen_time_today.dart';

/// The rules a parent can open from the Edit rules list, in the order they are shown.
enum RulesSection { limits, bedtime, schoolHours, webFilter, apps, routines }

/// The name of a rule: the row's title in the list, and the page title once it is open.
String rulesSectionTitle(AppLocalizations l10n, RulesSection section) => switch (section) {
      RulesSection.limits => l10n.insightsTrendLimitLine,
      RulesSection.bedtime => l10n.bedtime,
      RulesSection.schoolHours => l10n.schoolHours,
      RulesSection.webFilter => l10n.tabWebFilter,
      RulesSection.apps => l10n.tabApps,
      RulesSection.routines => l10n.tabRoutines,
    };

/// A weekday set in the app's own words (#1552): «من … إلى …» in Arabic, `Mon–Fri` elsewhere.
String ruleDaysText(BuildContext context, List<int> days) {
  final l10n = context.l10n;
  if (Localizations.localeOf(context).languageCode != 'ar') {
    return dayRangeLabel(days, l10n.weekdayShort);
  }
  return arabicDayRangeLabel(
    days,
    (first, last) => l10n.screenTimeDaysRange(l10n.weekdayShort(first), l10n.weekdayShort(last)),
    l10n.weekdayShort,
  );
}

/// Every rule on one page with its current setting. The list shows and edits the editor's own [draft],
/// so an unsaved change is visible here before Save. Bedtime and School hours can be switched on and
/// off in place; tapping a row opens that rule's controls.
class RulesOverviewList extends StatelessWidget {
  final RuleSet draft;

  /// The child's devices: a category that none of them blocks isn't counted as blocked (#2288).
  final List<Device> devices;

  /// Shows a stored `HH:mm` in the phone's own clock (#1613).
  final String Function(String stored) displayTime;
  final ValueChanged<RulesSection> onOpen;
  final ValueChanged<bool> onBedtimeChanged;
  final ValueChanged<bool> onSchoolHoursChanged;

  const RulesOverviewList({
    super.key,
    required this.draft,
    required this.devices,
    required this.displayTime,
    required this.onOpen,
    required this.onBedtimeChanged,
    required this.onSchoolHoursChanged,
  });

  static const int _routinesNamed = 2;

  List<String> _limitLines(BuildContext context) {
    final l10n = context.l10n;
    final st = draft.screenTime;
    String limit(int minutes) => isFiniteDailyLimit(minutes) ? formatLimitDuration(l10n, minutes) : l10n.appsNoLimit;
    final weekend = otherLimitDays(st.schoolDays);
    return [
      if (st.schoolDays.isNotEmpty)
        l10n.rulesDaysValue(ruleDaysText(context, st.schoolDays), limit(st.dailyLimitMinutes)),
      if (weekend.isNotEmpty) l10n.rulesDaysValue(ruleDaysText(context, weekend), limit(st.weekendLimitMinutes)),
    ];
  }

  List<String> _appLines(AppLocalizations l10n) {
    final blocked = draft.appRules.where((r) => r.action == 'block').length;
    final limited = draft.appRules.where((r) => r.action == 'time_limit').length;
    final always = draft.alwaysAllowedApps.length;
    return [
      if (blocked > 0) l10n.rulesAppsBlocked(blocked),
      if (limited > 0) l10n.rulesAppsLimited(limited),
      if (always > 0) l10n.rulesAppsAlwaysAllowed(always),
      if (blocked + limited + always == 0) l10n.rulesAppsNone,
    ];
  }

  List<String> _routineLines(AppLocalizations l10n) {
    final routines = draft.routines;
    if (routines.isEmpty) return [l10n.rulesRoutinesNone];
    return [
      for (final r in routines.take(_routinesNamed))
        l10n.rulesNameAndTime(
          firstStrongIsolate(r.name),
          // Saved without a day it never runs (#2731), so the times would promise too much.
          r.days.isEmpty ? l10n.routineNoDays : _range(l10n, r.startTime, r.endTime),
        ),
      if (routines.length > _routinesNamed) l10n.rulesRoutinesMore(routines.length - _routinesNamed),
    ];
  }

  String _range(AppLocalizations l10n, String start, String end) =>
      l10n.rulesTimeRange(displayTime(start), displayTime(end));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final st = draft.screenTime;
    final wf = draft.webFilter;

    Widget row(
      RulesSection section,
      IconData icon,
      List<String> lines, {
      bool? on,
      Key? switchKey,
      ValueChanged<bool>? onSwitch,
    }) =>
        _RuleRow(
          key: ValueKey('rulesRow-${section.name}'),
          icon: icon,
          title: rulesSectionTitle(l10n, section),
          lines: lines,
          on: on,
          switchKey: switchKey,
          onSwitch: onSwitch,
          onTap: () => onOpen(section),
        );

    return ListView(
      // A PageStorageKey, so coming back from a rule lands where the parent left the list.
      key: const PageStorageKey<String>('rulesOverviewList'),
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.lg),
      children: [
        row(RulesSection.limits, Icons.hourglass_bottom, _limitLines(context)),
        row(
          RulesSection.bedtime,
          Icons.bedtime_outlined,
          [st.bedtimeEnabled ? _range(l10n, st.bedtimeStart, st.bedtimeEnd) : l10n.off],
          on: st.bedtimeEnabled,
          switchKey: const ValueKey('bedtimeEnabledSwitch'),
          onSwitch: onBedtimeChanged,
        ),
        row(
          RulesSection.schoolHours,
          Icons.school_outlined,
          [
            if (!st.schoolHoursEnabled)
              l10n.off
            else if (st.schoolDays.isEmpty)
              l10n.rulesNoSchoolDays
            else
              l10n.rulesNameAndTime(
                ruleDaysText(context, st.schoolDays),
                _range(l10n, st.schoolStart, st.schoolEnd),
              ),
          ],
          on: st.schoolHoursEnabled,
          switchKey: const ValueKey('schoolHoursEnabledSwitch'),
          onSwitch: onSchoolHoursChanged,
        ),
        row(RulesSection.webFilter, Icons.public, [
          l10n.rulesCategoriesBlocked(wf.blockedCategories.where((c) => !notCalledBlocked(c, devices)).length),
          wf.safeSearchEnforced ? l10n.rulesSafeSearchOn : l10n.rulesSafeSearchOff,
        ]),
        row(RulesSection.apps, Icons.apps, _appLines(l10n)),
        row(RulesSection.routines, Icons.event_repeat, _routineLines(l10n)),
      ],
    );
  }
}

/// One rule: its name, its current setting, and either an arrow or an on/off switch. With a switch the
/// row has two targets, the text (opens the rule) and the switch, split by a line so both are visible.
class _RuleRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final List<String> lines;
  final bool? on;
  final Key? switchKey;
  final ValueChanged<bool>? onSwitch;
  final VoidCallback onTap;

  const _RuleRow({
    super.key,
    required this.icon,
    required this.title,
    required this.lines,
    required this.onTap,
    this.on,
    this.switchKey,
    this.onSwitch,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final on = this.on;
    // At large text the words need the width more than the picture does.
    final showIcon = MediaQuery.textScalerOf(context).scale(1) < 1.5;
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpace.sm),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Semantics(
                button: true,
                child: InkWell(
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: Row(
                      children: [
                        if (showIcon) ...[
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: tokens.primaryContainer,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                            child: Icon(icon, color: tokens.onPrimaryContainer),
                          ),
                          const SizedBox(width: AppSpace.md),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(title, style: textTheme.titleMedium),
                              for (final line in lines)
                                Text(
                                  line,
                                  style: textTheme.bodyMedium?.copyWith(color: tokens.onSurfaceVariant),
                                ),
                            ],
                          ),
                        ),
                        if (on == null) Icon(Icons.chevron_right, color: tokens.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (on != null) ...[
              const VerticalDivider(width: 1, indent: AppSpace.md, endIndent: AppSpace.md),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
                child: Center(
                  child: MergeSemantics(
                    child: Semantics(
                      label: title,
                      child: Switch(key: switchKey, value: on, onChanged: onSwitch),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

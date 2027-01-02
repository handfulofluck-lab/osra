import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';
import '../../widgets/time_entry.dart';
import '../rules/rules_editor_screen.dart' show kNoLimitMinutes;
import 'insights_sections.dart';

/// Sort modes for the Insights v2 per-category app breakdown (#1305 item 14).
enum InsightsSortMode { time, category }

/// True when the active theme targets iOS (enables richer Cupertino controls,
/// inset grouped cards, smooth gradient trend fill, and layered ring styling).
bool isCupertinoInsights(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.iOS;

/// Formats any Insights duration >= 60 min as hours (+ minutes when non-zero),
/// and < 60 min with `minutesShort`.
String formatInsightsDuration(AppLocalizations l10n, int minutes) {
  final clamped = minutes < 0 ? 0 : minutes;
  if (clamped < 60) return l10n.minutesShort(clamped);
  final hours = clamped ~/ 60;
  final remainder = clamped % 60;
  if (remainder == 0) return l10n.hoursShort(hours);
  return l10n.hoursMinutesShort(hours, remainder);
}

/// True when [minutes] represents a finite numeric daily limit (`1..1439`),
/// excluding unset (`<= 0`) and unlimited (`>= kNoLimitMinutes`).
bool isFiniteDailyLimit(int minutes) =>
    minutes > 0 && minutes < kNoLimitMinutes;

/// True when today's daily budget had a finite scheduled limit (`1..1439`)
/// and an active today-only bonus raised the effective limit to
/// `>= kNoLimitMinutes` (for example a rest-of-today grant).
bool isInsightsRestOfTodayUnlimited(InsightsDailyLimitRing daily) =>
    isFiniteDailyLimit(daily.limitMinutes) &&
    daily.bonusMinutes > 0 &&
    daily.effectiveLimitMinutes >= kNoLimitMinutes;

/// Target route for 1-tap navigation on social, call, and SMS timeline rows,
/// or `null` for non-navigable rows.
String? insightsTimelineRoute(String childId, InsightsTimelineItem item) {
  switch (item.kind) {
    case 'social':
      final concernId =
          item.id.startsWith('soc-') ? item.id.substring(4) : item.id;
      return Uri(
        path: '/child/$childId/social',
        queryParameters: concernId.isNotEmpty ? {'concernId': concernId} : null,
      ).toString();
    case 'call':
    case 'sms':
      return '/child/$childId/social';
    default:
      return null;
  }
}

/// Brightness-aware, distinct palette for the 7 Insights v2 categories,
/// sourced from `AppTokens` (mirrored from `docs/design/tokens.json`).
Color insightsCategoryColor(BuildContext context, String category) =>
    context.tokens.usageCategoryColor(category);

IconData insightsCategoryIcon(String category) => switch (category) {
      'social' => Icons.people_outline,
      'video' => Icons.play_circle_outline,
      'games' => Icons.sports_esports_outlined,
      'browsing' => Icons.language_outlined,
      'learning' => Icons.school_outlined,
      'communication' => Icons.chat_bubble_outline,
      _ => Icons.apps_outlined,
    };

String insightsCategoryLabel(AppLocalizations l10n, String category) =>
    switch (category) {
      'social' => l10n.insightsCategorySocial,
      'video' => l10n.insightsCategoryVideo,
      'games' => l10n.insightsCategoryGames,
      'browsing' => l10n.insightsCategoryBrowsing,
      'learning' => l10n.insightsCategoryLearning,
      'communication' => l10n.insightsCategoryCommunication,
      _ => l10n.insightsCategoryOther,
    };

/// Full Insights v2 experience: window switcher, limit rings, category donut,
/// per-category views sortable by time or category, daily trend line,
/// chronological timeline, and web/communication summary.
class InsightsV2View extends StatefulWidget {
  final ChildInsightsV2 insights;
  final int days;
  final ValueChanged<int> onDaysChanged;

  /// Rows the screen owns, shown in the list of details under this view's own
  /// timeline and app rows, in this order.
  final Widget? webRow;
  final Widget? callsAndTextsRow;
  final Widget? socialRow;
  final Widget? historyRow;

  /// Which rows are open. The screen passes its own, so a row stays open while
  /// another number of days loads.
  final InsightsSectionControllers? sectionControllers;
  final ScrollController? scrollController;
  final ValueChanged<InsightsTimelineItem>? onTimelineItemTap;

  /// #1932: shown in place of the platform-dependent usage sections while the
  /// device list is pending or failed (a progress indicator or an inline retry).
  final Widget? usagePlaceholder;

  /// #442: says which phone doesn't send its screen time, above the numbers that miss it.
  final Widget? appInfoOffNotice;

  /// #442: no device sends minutes, so a zero is not a measurement and isn't shown.
  final bool noMinutesSent;

  /// #628: a zero may only mean that nobody counted, so the page says that the time isn't available.
  final bool zeroUnproven;

  const InsightsV2View({
    super.key,
    required this.insights,
    required this.days,
    required this.onDaysChanged,
    this.webRow,
    this.callsAndTextsRow,
    this.socialRow,
    this.historyRow,
    this.sectionControllers,
    this.scrollController,
    this.onTimelineItemTap,
    this.usagePlaceholder,
    this.appInfoOffNotice,
    this.noMinutesSent = false,
    this.zeroUnproven = false,
  });

  @override
  State<InsightsV2View> createState() => _InsightsV2ViewState();
}

class _InsightsV2ViewState extends State<InsightsV2View> {
  String? _selectedCategory;
  InsightsSortMode _sortMode = InsightsSortMode.time;
  bool _showAllTimeline = false;
  InsightsSectionControllers? _ownSections;

  InsightsSectionControllers get _sections =>
      widget.sectionControllers ??
      (_ownSections ??= InsightsSectionControllers());

  @override
  void dispose() {
    _ownSections?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant InsightsV2View oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedCategory != null &&
        !widget.insights.categories.any(
          (c) => c.category == _selectedCategory,
        )) {
      _selectedCategory = null;
    }
  }

  void _toggleCategory(String? category) {
    setState(() {
      if (category == null || _selectedCategory == category) {
        _selectedCategory = null;
      } else {
        _selectedCategory = category;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final insights = widget.insights;
    final isIos = isCupertinoInsights(context);
    final noMinutesSent = widget.noMinutesSent || widget.zeroUnproven;

    final filteredApps = _selectedCategory == null
        ? insights.apps
        : insights.apps
            .where((a) => a.category == _selectedCategory)
            .toList(growable: false);

    final filteredCategories = _selectedCategory == null
        ? insights.categories
        : insights.categories
            .where((c) => c.category == _selectedCategory)
            .toList(growable: false);

    // #1058: recorded screen time (headline) vs time attributed to apps
    // (breakdown). The attributed sum is the sum of category minutes; the
    // selected category uses its own total for the centre and filtered rows.
    final attributedTotal = insights.categories.fold<int>(
      0,
      (sum, cat) => sum + cat.minutes,
    );
    final selectedRollup = _selectedCategory == null
        ? null
        : insights.categories
            .where((c) => c.category == _selectedCategory)
            .firstOrNull;
    final breakdownTotal = selectedRollup?.minutes ?? attributedTotal;
    final breakdownBasis = _selectedCategory == null
        ? l10n.insightsAttributedToApps
        : insightsCategoryLabel(l10n, _selectedCategory!);
    final hasBreakdown = attributedTotal > 0;
    final breakdownUnavailable =
        insights.totalAppMinutes > 0 && attributedTotal == 0;

    final timeline = insights.timeline;
    final mostUsed = _mostUsed(l10n, insights);

    Widget timelineRow() => InsightsSectionRow(
          key: const ValueKey('insightsSection-timeline'),
          icon: Icons.history,
          title: l10n.insightsTimelineTitle,
          summary: timeline.isEmpty
              ? l10n.insightsTimelineEmpty
              : l10n.insightsLatest(
                  insightsTimelineSummary(l10n, timeline.first),
                ),
          controller: _sections[InsightsSection.timeline],
          child: timeline.isEmpty
              ? null
              : _InsightsTimelineList(
                  childId: insights.childId,
                  items: timeline,
                  showAll: _showAllTimeline,
                  onToggleShowAll: () =>
                      setState(() => _showAllTimeline = !_showAllTimeline),
                  onItemTap: widget.onTimelineItemTap,
                ),
        );

    Widget breakdownRow() => InsightsSectionRow(
          key: const ValueKey('insightsSection-apps'),
          icon: Icons.apps_outlined,
          title: l10n.insightsTimeByAppTitle,
          summary: breakdownUnavailable
              ? l10n.insightsAppBreakdownUnavailable
              : mostUsed,
          summaryKey: breakdownUnavailable
              ? const ValueKey('insightsAppBreakdownUnavailable')
              : null,
          controller: _sections[InsightsSection.apps],
          child: breakdownUnavailable
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      label: l10n.insightsBreakdownHeaderA11y(
                        breakdownBasis,
                        formatInsightsDuration(l10n, breakdownTotal),
                      ),
                      excludeSemantics: true,
                      child: Text(
                        l10n.insightsAttributedToApps,
                        key: const ValueKey('insightsBreakdownTitle'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (insights.totalAppMinutes != attributedTotal) ...[
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        l10n.insightsAppTimesMayDiffer,
                        key: const ValueKey('insightsAppTimesMayDiffer'),
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: context.tokens.onSurfaceVariant),
                      ),
                    ],
                    if (insights.categories.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.md),
                      _InsightsCategoryDonut(
                        categories: insights.categories,
                        totalMinutes: attributedTotal,
                        selectedCategory: _selectedCategory,
                        onCategorySelected: _toggleCategory,
                        isIos: isIos,
                      ),
                    ],
                    if (insights.apps.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.lg),
                      _InsightsAppsSection(
                        key: const ValueKey('insightsAppsSection'),
                        apps: filteredApps,
                        categories: filteredCategories,
                        totalMinutes: breakdownTotal,
                        sortMode: _sortMode,
                        onSortChanged: (mode) =>
                            setState(() => _sortMode = mode),
                        isIos: isIos,
                        showGroupHeadings: _selectedCategory == null,
                      ),
                    ],
                  ],
                ),
        );

    final hasUsage = widget.usagePlaceholder == null && !insights.isEmpty;

    return ListView(
      key: const ValueKey('insightsV2List'),
      controller: widget.scrollController,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      children: [
        if (widget.usagePlaceholder == null &&
            widget.appInfoOffNotice != null) ...[
          CardTheme(
            // As wide as the cards below it.
            data: CardTheme.of(context).copyWith(margin: EdgeInsets.zero),
            child: widget.appInfoOffNotice!,
          ),
          const SizedBox(height: AppSpace.md),
        ],
        if (hasUsage) ...[
          _InsightsTodayCard(
            daily: insights.dailyRing,
            hideRecorded: noMinutesSent && insights.dailyRing.usedMinutes == 0,
            unavailableText: widget.zeroUnproven ? l10n.homeRecordedUnavailable : null,
            appRings: insights.appRings,
            isIos: isIos,
          ),
          const SizedBox(height: AppSpace.lg),
        ],
        _InsightsWindowSelector(
          days: widget.days,
          onChanged: widget.onDaysChanged,
        ),
        const SizedBox(height: AppSpace.md),
        if (widget.usagePlaceholder != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: widget.usagePlaceholder!,
          )
        else if (insights.isEmpty && (!noMinutesSent || widget.zeroUnproven))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
            child: Center(
              child: Text(
                widget.zeroUnproven ? l10n.homeRecordedUnavailable : l10n.noActivityDays(widget.days),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else if (!(noMinutesSent && insights.totalAppMinutes == 0))
          _InsightsSurfaceCard(
            isIos: isIos,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // One stop for a screen reader, apart from the chart below it.
                Semantics(
                  container: true,
                  child: _RecordedTotal(
                    days: widget.days,
                    minutes: insights.totalAppMinutes,
                  ),
                ),
                if (insights.trend.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.lg),
                  _InsightsTrend(
                    trend: insights.trend,
                    avgDailyMinutes: insights.avgDailyMinutes,
                    todayUnlimited:
                        isInsightsRestOfTodayUnlimited(insights.dailyRing),
                    isIos: isIos,
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: AppSpace.md),
        InsightsSectionsCard(
          rows: [
            if (hasUsage && !insights.timelineWithheld) timelineRow(),
            if (hasUsage && (hasBreakdown || breakdownUnavailable))
              breakdownRow(),
            if (widget.usagePlaceholder != null || hasUsage)
              if (widget.webRow != null) widget.webRow!,
            if (widget.callsAndTextsRow != null) widget.callsAndTextsRow!,
            if (widget.usagePlaceholder != null || hasUsage)
              if (widget.socialRow != null) widget.socialRow!,
            if (widget.historyRow != null) widget.historyRow!,
          ],
        ),
      ],
    );
  }

  /// "Most used: YouTube, 3 h 15 min", or the busiest category when the server
  /// sent categories without apps.
  static String? _mostUsed(AppLocalizations l10n, ChildInsightsV2 insights) {
    if (insights.apps.isNotEmpty) {
      final top = insights.apps.reduce((a, b) => b.minutes > a.minutes ? b : a);
      return l10n.insightsMostUsed(
        ltrIsolate(top.name),
        formatInsightsDuration(l10n, top.minutes),
      );
    }
    if (insights.categories.isEmpty) return null;
    final top =
        insights.categories.reduce((a, b) => b.minutes > a.minutes ? b : a);
    return l10n.insightsMostUsed(
      insightsCategoryLabel(l10n, top.category),
      formatInsightsDuration(l10n, top.minutes),
    );
  }
}

/// The recorded total for the chosen number of days.
class _RecordedTotal extends StatelessWidget {
  final int days;
  final int minutes;

  const _RecordedTotal({required this.days, required this.minutes});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final small = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(color: context.tokens.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.insightsRecordedScreenTime,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          formatInsightsDuration(l10n, minutes),
          style: Theme.of(context)
              .textTheme
              .titleLarge
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(l10n.insightsRecordedMayBeIncomplete, style: small),
        const SizedBox(height: AppSpace.xxs),
        Text(l10n.insightsLastDays(days), style: small),
      ],
    );
  }
}

/// Grouped surface card: on iOS uses rounded inset grouped styling with a soft
/// hairline border; on Android uses clean Material 3 `AppTokens.surfaceContainer`.
class _InsightsSurfaceCard extends StatelessWidget {
  final bool isIos;
  final Widget child;
  final Key? cardKey;

  const _InsightsSurfaceCard({
    required this.isIos,
    required this.child,
    this.cardKey,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (isIos) {
      return Container(
        key: cardKey,
        decoration: BoxDecoration(
          color: tokens.surfaceContainer,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: tokens.border.withValues(alpha: 0.45),
            width: 0.5,
          ),
        ),
        padding: const EdgeInsets.all(AppSpace.lg),
        child: child,
      );
    }
    return Card(
      key: cardKey,
      margin: EdgeInsets.zero,
      elevation: tokens.elevationCard,
      color: tokens.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Padding(padding: const EdgeInsets.all(AppSpace.lg), child: child),
    );
  }
}

/// Window selector (`7d` / `14d` / `30d`), Cupertino sliding pill on iPhone
/// and Material 3 SegmentedButton on Android.
class _InsightsWindowSelector extends StatelessWidget {
  final int days;
  final ValueChanged<int> onChanged;

  const _InsightsWindowSelector({required this.days, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isIos = isCupertinoInsights(context);
    Widget label(int d) => Semantics(
          label: l10n.reportWindowDays(d),
          excludeSemantics: true,
          child: Text(l10n.daysShort(d)),
        );
    if (isIos) {
      return SizedBox(
        width: double.infinity,
        child: CupertinoSlidingSegmentedControl<int>(
          key: const ValueKey('insightsWindowControlIos'),
          groupValue: days,
          children: {
            7: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.xs,
              ),
              child: label(7),
            ),
            14: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.xs,
              ),
              child: label(14),
            ),
            30: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.xs,
              ),
              child: label(30),
            ),
          },
          onValueChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      );
    }
    return SegmentsOrWrap(
      labels: [for (final d in const [7, 14, 30]) l10n.daysShort(d)],
      wrapped: Wrap(
        key: const ValueKey('insightsWindowControl'),
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          for (final d in const [7, 14, 30])
            ChoiceChip(
              label: label(d),
              showCheckmark: false,
              selected: days == d,
              onSelected: (_) => onChanged(d),
            ),
        ],
      ),
      segmented: SegmentedButton<int>(
        key: const ValueKey('insightsWindowControl'),
        showSelectedIcon: false,
        segments: [
          for (final d in const [7, 14, 30])
            ButtonSegment(value: d, label: label(d)),
        ],
        selected: {days},
        onSelectionChanged: (s) => onChanged(s.first),
      ),
    );
  }
}

/// Draws `"left · right"` on one line when it fits, or two separate lines
/// without the middle dot when narrow / at 200 % text scale (#841 RTL rule).
class _ResponsiveDotLine extends StatelessWidget {
  final String combined;
  final TextStyle? style;

  const _ResponsiveDotLine({required this.combined, this.style});

  static final _sep = RegExp(r'\s*\u00B7\s*');

  @override
  Widget build(BuildContext context) {
    final parts = combined.split(_sep);
    if (parts.length < 2) return Text(combined, style: style);
    final left = parts.first.trim();
    final right = parts.sublist(1).join(' \u00B7 ').trim();
    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveStyle = style ?? DefaultTextStyle.of(context).style;
        final painter = TextPainter(
          text: TextSpan(text: combined, style: effectiveStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout(maxWidth: constraints.maxWidth);
        if (!painter.didExceedMaxLines) {
          return Text(combined, style: style);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(left, style: style),
            Text(right, style: style),
          ],
        );
      },
    );
  }
}

/// A bar that fills towards a time limit, from the reading start of the line.
class LimitBarPainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color trackColor;
  final TextDirection textDirection;

  const LimitBarPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    required this.textDirection,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      Paint()..color = trackColor,
    );
    final clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0) return;
    // Never narrower than it is tall, so one minute still shows as a dot.
    final width = math.max(size.height, size.width * clamped);
    final left = textDirection == TextDirection.rtl ? size.width - width : 0.0;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, 0, width, size.height),
        radius,
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant LimitBarPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.textDirection != textDirection;
}

class _LimitBar extends StatelessWidget {
  final double progress;
  final Color color;
  final double height;

  const _LimitBar({
    super.key,
    required this.progress,
    required this.color,
    required this.height,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: height,
        child: CustomPaint(
          painter: LimitBarPainter(
            progress: progress,
            color: color,
            trackColor: context.tokens.border,
            textDirection: Directionality.of(context),
          ),
        ),
      );
}

/// Semantic limit color: ok (<80%), warn (80-99%), danger (>=100%).
Color limitRingColor(AppTokens tokens, int used, int limit) {
  if (limit <= 0) return tokens.primary;
  final ratio = used / limit;
  if (ratio >= 1.0) return tokens.danger;
  if (ratio >= 0.8) return tokens.warn;
  return tokens.ok;
}

/// Whole percent for a per-app limit ring (#1977).
///
/// Ordinary rounding, except that the label never enters the next colour band
/// before [limitRingColor] does: below 80 % it stops at 79, below 100 % at 99.
int limitRingPercent(int used, int limit) {
  if (limit <= 0) return 0;
  final ratio = used / limit;
  final rounded = (ratio * 100).round();
  if (ratio < 0.8) return math.min(rounded, 79);
  if (ratio < 1.0) return math.min(rounded, 99);
  return rounded;
}

/// Today first: the time recorded so far, the limit it counts towards, and each
/// app that has its own limit.
class _InsightsTodayCard extends StatelessWidget {
  final InsightsDailyLimitRing daily;

  /// #442: no device sent minutes today, so there is no recorded time to show.
  final bool hideRecorded;

  /// Stands in place of the hidden time when no notice above says why.
  final String? unavailableText;
  final List<InsightsAppLimitRing> appRings;
  final bool isIos;

  const _InsightsTodayCard({
    required this.daily,
    required this.hideRecorded,
    this.unavailableText,
    required this.appRings,
    required this.isIos,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final effectiveLimit = daily.effectiveLimitMinutes;
    final hasFiniteLimit = isFiniteDailyLimit(effectiveLimit);
    final isRestOfToday =
        !hasFiniteLimit && isInsightsRestOfTodayUnlimited(daily);
    final limitStyle = text.bodyLarge?.copyWith(color: tokens.onSurfaceVariant);

    return _InsightsSurfaceCard(
      cardKey: const ValueKey('insightsLimitRingsSection'),
      isIos: isIos,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(l10n.p14DayToday, style: text.titleMedium),
          ),
          const SizedBox(height: AppSpace.xs),
          if (!hideRecorded) ...[
            Text(
              l10n.insightsRingRecordedOnly(
                formatInsightsDuration(l10n, daily.usedMinutes),
              ),
              key: const ValueKey('insightsRingRecordedOnly'),
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: AppSpace.xxs),
          ] else if (unavailableText != null) ...[
            Text(
              unavailableText!,
              key: const ValueKey('insightsRingUnavailable'),
              style: text.bodyLarge,
            ),
            const SizedBox(height: AppSpace.xxs),
          ],
          if (hasFiniteLimit) ...[
            Text(
              l10n.insightsRingLimitOnly(
                formatInsightsDuration(l10n, effectiveLimit),
              ),
              key: const ValueKey('insightsRingLimitOnly'),
              style: limitStyle,
            ),
            if (daily.bonusMinutes > 0) ...[
              const SizedBox(height: AppSpace.xxs),
              Text(
                l10n.insightsBonusIncluded(
                  formatInsightsDuration(l10n, daily.bonusMinutes),
                ),
                style: text.labelMedium?.copyWith(color: tokens.primary),
              ),
            ],
            // At or over the limit the bar would be full and grey, which reads as
            // "fine" beside the red app bars, so the text stands alone (#2122).
            if (!hideRecorded && daily.usedMinutes < effectiveLimit) ...[
              const SizedBox(height: AppSpace.sm),
              // The two lines above say the same to a screen reader.
              ExcludeSemantics(
                child: _LimitBar(
                  key: const ValueKey('dailyLimitRing'),
                  progress: daily.usedMinutes / effectiveLimit,
                  color: tokens.onSurfaceVariant,
                  height: 10,
                ),
              ),
            ],
          ] else
            // With no daily limit there is nothing to measure, so no bar (#1968).
            Text(
              isRestOfToday ? l10n.homeNoLimitToday : l10n.insightsNoDailyLimit,
              style: limitStyle,
            ),
          for (final ring in appRings) ...[
            const SizedBox(height: AppSpace.lg),
            _AppLimitRow(ring: ring),
          ],
        ],
      ),
    );
  }
}

/// One app with its own limit: name, time used of the limit, and a bar with the
/// whole percent.
class _AppLimitRow extends StatelessWidget {
  final InsightsAppLimitRing ring;

  const _AppLimitRow({required this.ring});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final ratio =
        ring.limitMinutes > 0 ? ring.usedMinutes / ring.limitMinutes : 0.0;
    final color = limitRingColor(tokens, ring.usedMinutes, ring.limitMinutes);

    return Column(
      key: ValueKey('appLimitRing-${ring.packageId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpace.md,
          children: [
            Text(ltrIsolate(ring.name), style: text.bodyLarge),
            _ResponsiveDotLine(
              combined: l10n.insightsRingUsedOfLimit(
                formatInsightsDuration(l10n, ring.usedMinutes),
                formatInsightsDuration(l10n, ring.limitMinutes),
              ),
              style: text.bodyMedium?.copyWith(color: tokens.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: [
            Expanded(
              child: _LimitBar(progress: ratio, color: color, height: 6),
            ),
            const SizedBox(width: AppSpace.sm),
            Text(
              l10n.insightsSharePercent(
                limitRingPercent(ring.usedMinutes, ring.limitMinutes),
              ),
              style: text.labelMedium
                  ?.copyWith(color: color, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ],
    );
  }
}

/// Interactive category donut chart + filter chips.
class _InsightsCategoryDonut extends StatelessWidget {
  final List<InsightsCategoryRollup> categories;
  final int totalMinutes;
  final String? selectedCategory;
  final ValueChanged<String?> onCategorySelected;
  final bool isIos;

  const _InsightsCategoryDonut({
    required this.categories,
    required this.totalMinutes,
    required this.selectedCategory,
    required this.onCategorySelected,
    required this.isIos,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final selected = selectedCategory == null
        ? null
        : categories.where((c) => c.category == selectedCategory).firstOrNull;

    final centerCaption = selected != null
        ? insightsCategoryLabel(l10n, selected.category)
        : l10n.insightsAttributedCenterCaption;
    final centerValue = formatInsightsDuration(
      l10n,
      selected != null ? selected.minutes : totalMinutes,
    );
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final holeRadius = isIos ? 54.0 : 50.0;
    final innerReadoutBox = holeRadius * 2 * 0.65;
    final valueStyle = Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600);
    final captionStyle = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: tokens.onSurfaceVariant);
    bool fitsInHole(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      return painter.width <= innerReadoutBox;
    }

    // #1058 readability: keep the value legible; move the caption under the
    // chart when value + caption cannot share the donut hole at this size,
    // and move a long value itself outside the chart when it cannot fit alone.
    final valueFitsInHole = fitsInHole(centerValue, valueStyle);
    final captionFitsInHole = !largeText &&
        valueFitsInHole &&
        fitsInHole(centerCaption, captionStyle);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.insightsCategoriesTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpace.md),
        Center(
          child: SizedBox(
            key: const ValueKey('insightsCategoryDonut'),
            height: 184,
            width: 184,
            child: Stack(
              alignment: Alignment.center,
              children: [
                PieChart(
                  PieChartData(
                    centerSpaceRadius: holeRadius,
                    sectionsSpace: isIos ? 3 : 2,
                    pieTouchData: PieTouchData(
                      enabled: true,
                      touchCallback: (event, response) {
                        if (!event.isInterestedForInteractions) return;
                        final idx =
                            response?.touchedSection?.touchedSectionIndex;
                        if (idx != null &&
                            idx >= 0 &&
                            idx < categories.length) {
                          onCategorySelected(categories[idx].category);
                        }
                      },
                    ),
                    sections: [
                      for (final cat in categories)
                        PieChartSectionData(
                          value: math.max(1, cat.minutes).toDouble(),
                          color: insightsCategoryColor(context, cat.category),
                          radius: cat.category == selectedCategory
                              ? (isIos ? 36 : 34)
                              : (isIos ? 28 : 26),
                          showTitle: false,
                        ),
                    ],
                  ),
                ),
                if (!largeText && valueFitsInHole)
                  Semantics(
                    container: true,
                    label: '$centerCaption, $centerValue',
                    excludeSemantics: true,
                    child: SizedBox(
                      width: innerReadoutBox,
                      height: innerReadoutBox,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              centerValue,
                              style: valueStyle,
                              textAlign: TextAlign.center,
                            ),
                            if (captionFitsInHole)
                              Text(
                                centerCaption,
                                style: captionStyle,
                                textAlign: TextAlign.center,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (largeText || !valueFitsInHole) ...[
          const SizedBox(height: AppSpace.sm),
          Center(
            child: Semantics(
              container: true,
              label: '$centerCaption, $centerValue',
              excludeSemantics: true,
              child: Text(
                centerValue,
                key: const ValueKey('insightsDonutValue'),
                style: valueStyle,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
        if (!captionFitsInHole) ...[
          const SizedBox(height: AppSpace.xs),
          Center(
            child: ExcludeSemantics(
              child: Text(
                centerCaption,
                key: const ValueKey('insightsDonutCaption'),
                style: largeText
                    ? Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: tokens.onSurfaceVariant,
                        )
                    : captionStyle,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.xs,
          children: [
            _CategoryFilterPill(
              key: const ValueKey('categoryFilter-all'),
              selected: selectedCategory == null,
              label: l10n.insightsAllCategories,
              onTap: () => onCategorySelected(null),
            ),
            for (final cat in categories)
              _CategoryFilterPill(
                key: ValueKey('categoryFilter-${cat.category}'),
                selected: selectedCategory == cat.category,
                dotColor: insightsCategoryColor(context, cat.category),
                label:
                    '${insightsCategoryLabel(l10n, cat.category)} ${ltrIsolate(l10n.insightsSharePercent(cat.sharePct))}',
                onTap: () => onCategorySelected(cat.category),
              ),
          ],
        ),
      ],
    );
  }
}

/// Multi-line safe category filter pill that never clips Arabic labels at 320 px / 200%.
class _CategoryFilterPill extends StatelessWidget {
  final bool selected;
  final Color? dotColor;
  final String label;
  final VoidCallback onTap;

  const _CategoryFilterPill({
    super.key,
    required this.selected,
    this.dotColor,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final bg = selected ? tokens.primaryContainer : Colors.transparent;
    final fg = selected ? tokens.onPrimaryContainer : tokens.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          side: BorderSide(
            color: selected ? Colors.transparent : tokens.border,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.xs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected && dotColor == null) ...[
                    Icon(Icons.check, size: 16, color: fg),
                    const SizedBox(width: AppSpace.xs),
                  ] else if (dotColor != null) ...[
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpace.xs),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      style: Theme.of(context)
                          .textTheme
                          .labelLarge
                          ?.copyWith(color: fg),
                      softWrap: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Per-category / flat-by-time app breakdown with sort toggle.
class _InsightsAppsSection extends StatelessWidget {
  final List<InsightsAppEntry> apps;
  final List<InsightsCategoryRollup> categories;
  final int totalMinutes;
  final InsightsSortMode sortMode;
  final ValueChanged<InsightsSortMode> onSortChanged;
  final bool isIos;
  final bool showGroupHeadings;

  const _InsightsAppsSection({
    super.key,
    required this.apps,
    required this.categories,
    required this.totalMinutes,
    required this.sortMode,
    required this.onSortChanged,
    required this.isIos,
    this.showGroupHeadings = true,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;

    final narrowSort = MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(1) > 1.4;
    final sortControl = isIos
        ? SizedBox(
            width: double.infinity,
            child: CupertinoSlidingSegmentedControl<InsightsSortMode>(
              key: const ValueKey('insightsSortSelectorIos'),
              groupValue: sortMode,
              children: {
                InsightsSortMode.time: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.sm,
                    vertical: AppSpace.xs,
                  ),
                  child: Text(l10n.insightsSortTime),
                ),
                InsightsSortMode.category: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.sm,
                    vertical: AppSpace.xs,
                  ),
                  child: Text(l10n.insightsSortCategory),
                ),
              },
              onValueChanged: (v) {
                if (v != null) onSortChanged(v);
              },
            ),
          )
        : narrowSort
            ? Wrap(
                key: const ValueKey('insightsSortSelector'),
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  _CategoryFilterPill(
                    selected: sortMode == InsightsSortMode.time,
                    label: l10n.insightsSortTime,
                    onTap: () => onSortChanged(InsightsSortMode.time),
                  ),
                  _CategoryFilterPill(
                    selected: sortMode == InsightsSortMode.category,
                    label: l10n.insightsSortCategory,
                    onTap: () => onSortChanged(InsightsSortMode.category),
                  ),
                ],
              )
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<InsightsSortMode>(
                  key: const ValueKey('insightsSortSelector'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: InsightsSortMode.time,
                      label: Text(l10n.insightsSortTime),
                    ),
                    ButtonSegment(
                      value: InsightsSortMode.category,
                      label: Text(l10n.insightsSortCategory),
                    ),
                  ],
                  selected: {sortMode},
                  onSelectionChanged: (s) => onSortChanged(s.first),
                ),
              );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          sortControl,
          const SizedBox(height: AppSpace.md),
          if (sortMode == InsightsSortMode.time)
            for (final app in apps)
              _AppUsageRow(
                key: ValueKey('insightsTimeRow-${app.packageId}'),
                app: app,
                denominator: math.max(1, totalMinutes),
              )
          else
            for (final cat in categories)
              Padding(
                key: ValueKey('insightsCategoryGroup-${cat.category}'),
                padding: const EdgeInsets.only(bottom: AppSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showGroupHeadings)
                      Semantics(
                        header: true,
                        label: l10n.insightsBreakdownHeaderA11y(
                          insightsCategoryLabel(l10n, cat.category),
                          formatInsightsDuration(l10n, cat.minutes),
                        ),
                        excludeSemantics: true,
                        child: Wrap(
                          spacing: AppSpace.sm,
                          runSpacing: AppSpace.xxs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Icon(
                              insightsCategoryIcon(cat.category),
                              size: 18,
                              color: insightsCategoryColor(
                                context,
                                cat.category,
                              ),
                            ),
                            Text(
                              insightsCategoryLabel(l10n, cat.category),
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            Text(
                              formatInsightsDuration(l10n, cat.minutes),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelMedium
                                  ?.copyWith(color: tokens.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    if (showGroupHeadings) const SizedBox(height: AppSpace.xs),
                    for (final app in cat.apps)
                      _AppUsageRow(
                        key: ValueKey(
                          'insightsCatAppRow-${cat.category}-${app.packageId}',
                        ),
                        app: app,
                        denominator: math.max(1, cat.minutes),
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _AppUsageRow extends StatelessWidget {
  final InsightsAppEntry app;
  final int denominator;

  const _AppUsageRow({super.key, required this.app, required this.denominator});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final color = insightsCategoryColor(context, app.category);
    final share = (app.minutes / denominator).clamp(0.0, 1.0);
    final pct = (share * 100).round();
    final narrow = MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(1) > 1.3;

    final nameWidget = Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            ltrIsolate(app.name),
            style: Theme.of(context).textTheme.bodyMedium,
            softWrap: true,
          ),
        ),
      ],
    );

    final minutesWidget = Text(
      formatInsightsDuration(l10n, app.minutes),
      style: Theme.of(context)
          .textTheme
          .labelMedium
          ?.copyWith(color: tokens.onSurfaceVariant),
    );

    return Semantics(
      label: l10n.insightsAppShareA11y(
        firstStrongIsolate(app.name),
        formatInsightsDuration(l10n, app.minutes),
        pct,
      ),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (narrow) ...[
              nameWidget,
              const SizedBox(height: AppSpace.xxs),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 18),
                child: minutesWidget,
              ),
            ] else
              Row(
                children: [
                  Expanded(child: nameWidget),
                  const SizedBox(width: AppSpace.sm),
                  minutesWidget,
                ],
              ),
            const SizedBox(height: AppSpace.xs),
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.xs),
                child: LinearProgressIndicator(
                  value: share,
                  minHeight: 6,
                  backgroundColor: tokens.surfaceVariant,
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              ),
            ),
            if (app.dailyLimitMinutes != null) ...[
              const SizedBox(height: AppSpace.xxs),
              _ResponsiveDotLine(
                combined: l10n.insightsRingUsedOfLimit(
                  formatInsightsDuration(l10n, app.todayMinutes),
                  formatInsightsDuration(l10n, app.dailyLimitMinutes!),
                ),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: limitRingColor(
                        tokens,
                        app.todayMinutes,
                        app.dailyLimitMinutes!,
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

/// Daily screen-time trend line chart with daily-limit dashed reference line.
///
/// The API trailing `days` series always ends on the family's local today
/// (`insightsV2.ts`), so when [todayUnlimited] is true because a today-only
/// bonus lifted today's budget to `>= kNoLimitMinutes`, the final day's
/// scheduled limit is excluded from both the y-axis scale and the reference
/// line/legend without altering earlier days' finite limits or any usage.
class _InsightsTrend extends StatelessWidget {
  final List<InsightsTrendPoint> trend;
  final int avgDailyMinutes;
  final bool todayUnlimited;
  final bool isIos;

  const _InsightsTrend({
    required this.trend,
    required this.avgDailyMinutes,
    required this.todayUnlimited,
    required this.isIos,
  });

  static double _maxY(
    List<InsightsTrendPoint> points, {
    bool todayUnlimited = false,
  }) {
    var peak = 0;
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final suppressTodayLimit = todayUnlimited && i == points.length - 1;
      final finiteLimit =
          !suppressTodayLimit && isFiniteDailyLimit(point.limitMinutes)
              ? point.limitMinutes
              : 0;
      peak = math.max(peak, math.max(point.minutes, finiteLimit));
    }
    if (peak <= 0) return 10;
    final raw = peak * 1.15;
    if (raw >= 60) {
      // Round up to an even hour count so maxY and maxY / 2 are clean hour ticks
      // (e.g. "2 h" / "4 h" instead of "2 h 47 min" / "5 h 34 min").
      final hours = (raw / 60).ceil();
      final evenHours = hours.isOdd ? hours + 1 : hours;
      return (evenHours * 60).toDouble();
    }
    return raw;
  }

  static double _axisWidth(
    BuildContext context,
    double maxY,
    double maxAvailableWidth,
  ) {
    final l10n = context.l10n;
    final candidates = [
      formatInsightsDuration(l10n, maxY.round()),
      formatInsightsDuration(l10n, (maxY / 2).round()),
    ];
    var widest = 0.0;
    for (final label in candidates) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: AppType.chartTick),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      if (painter.width > widest) widest = painter.width;
    }
    return math.min(
      widest.ceilToDouble() + AppSpace.sm,
      math.max(48.0, maxAvailableWidth * 0.4),
    );
  }

  static Map<int, String> _visibleBottomLabels(
    BuildContext context,
    List<InsightsTrendPoint> trend,
    double plotWidth,
    String Function(String iso) shortDay,
    String Function(String iso) shortNumericDay,
    String Function(String iso) shortDayNumber,
  ) {
    final n = trend.length;
    if (n == 0 || plotWidth <= 0) return const <int, String>{};
    final first = 0;
    final last = n - 1;
    final mid = n > 2 ? n ~/ 2 : null;

    Map<int, String> selectTier(
      String Function(String iso) formatLabel, {
      bool requireUniqueLabels = false,
    }) {
      final labels = <int, String>{};
      final widths = <int, double>{};

      String labelFor(int idx) =>
          labels.putIfAbsent(idx, () => formatLabel(trend[idx].day));

      double widthFor(int idx) => widths.putIfAbsent(idx, () {
            final painter = TextPainter(
              text: TextSpan(
                text: labelFor(idx),
                style: AppType.chartTick,
              ),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            return painter.width;
          });

      bool fits(Iterable<int> indices) {
        final entries = <(double, double)>[];
        final seenLabels = <String>{};
        for (final idx in indices) {
          if (requireUniqueLabels && !seenLabels.add(labelFor(idx))) {
            return false;
          }
          final width = widthFor(idx);
          if (width > plotWidth) return false;
          final portion = n > 1 ? idx / (n - 1) : 0.5;
          final position = portion * plotWidth;
          final left =
              math.min(math.max(position - width / 2, 0.0), plotWidth - width);
          entries.add((left, left + width));
        }
        entries.sort((a, b) => a.$1.compareTo(b.$1));
        for (var i = 0; i + 1 < entries.length; i++) {
          if (entries[i + 1].$1 < entries[i].$2 + AppSpace.sm) return false;
        }
        return true;
      }

      Map<int, String> result(Iterable<int> indices) =>
          {for (final idx in indices) idx: labelFor(idx)};

      final triple = <int>[
        first,
        if (mid != null) mid,
        if (last != first) last,
      ];
      if (fits(triple)) return result(triple);
      if (mid != null) {
        for (final pair in <List<int>>[
          [first, last],
          [first, mid],
          [mid, last],
        ]) {
          if (fits(pair)) return result(pair);
        }
      } else if (n > 1 && fits([first, last])) {
        return result([first, last]);
      }
      for (final single in <int>[
        last,
        first,
        if (mid != null) mid,
      ]) {
        if (fits([single])) return result([single]);
      }
      return const <int, String>{};
    }

    final fullDates = selectTier(shortDay);
    if (fullDates.isNotEmpty) return fullDates;
    final numericDates = selectTier(shortNumericDay);
    if (numericDates.isNotEmpty) return numericDates;
    return selectTier(shortDayNumber, requireUniqueLabels: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final locale = context.localeName;
    final maxY = _maxY(trend, todayUnlimited: todayUnlimited);
    final interval = maxY / 2;
    final peak = trend.fold<int>(0, (m, p) => math.max(m, p.minutes));
    final refLimit = (!todayUnlimited &&
            trend.isNotEmpty &&
            isFiniteDailyLimit(trend.last.limitMinutes))
        ? trend.last.limitMinutes
        : 0;
    final bottomReserved = MediaQuery.textScalerOf(context)
                .scale(AppType.chartTick.fontSize ?? 10) *
            1.6 +
        AppSpace.sm;

    String shortDay(String iso) {
      final d = DateTime.tryParse(iso);
      return d == null ? iso : DateFormat.MMMd(locale).format(d);
    }

    String shortNumericDay(String iso) {
      final d = DateTime.tryParse(iso);
      return d == null ? iso : DateFormat.Md(locale).format(d);
    }

    String shortDayNumber(String iso) {
      final d = DateTime.tryParse(iso);
      return d == null ? iso : DateFormat.d(locale).format(d);
    }

    final trendTitle = l10n.insightsTrendTitle;
    final trendSubtitle = l10n.insightsTrendRecordedPeakAndAvg(
      formatInsightsDuration(l10n, peak),
      formatInsightsDuration(l10n, avgDailyMinutes),
    );
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final dayList = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final point in trend)
          Semantics(
            container: true,
            label: l10n.insightsTrendDayPointA11y(
              shortDay(point.day),
              formatInsightsDuration(l10n, point.minutes),
            ),
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xxs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    shortDay(point.day),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: tokens.onSurfaceVariant,
                        ),
                  ),
                  Text(
                    formatInsightsDuration(l10n, point.minutes),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          container: true,
          label: '$trendTitle, $trendSubtitle',
          excludeSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                trendTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpace.xs),
              _ResponsiveDotLine(
                combined: trendSubtitle,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: tokens.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.md),
        ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final axisWidth = _axisWidth(context, maxY, constraints.maxWidth);
              final plotWidth = math.max(
                0.0,
                constraints.maxWidth - AppSpace.md - axisWidth,
              );
              final bottomLabels = _visibleBottomLabels(
                context,
                trend,
                plotWidth,
                shortDay,
                shortNumericDay,
                shortDayNumber,
              );
              return Padding(
                padding: const EdgeInsets.only(right: AppSpace.md),
                child: SizedBox(
                  key: const ValueKey('insightsTrendLineChart'),
                  height: 180,
                  child: LineChart(
                    LineChartData(
                      minY: 0,
                      maxY: maxY,
                      minX: 0,
                      maxX: math.max(1, trend.length - 1).toDouble(),
                      lineTouchData: LineTouchData(
                        enabled: true,
                        touchTooltipData: LineTouchTooltipData(
                          getTooltipColor: (_) => tokens.surface,
                          getTooltipItems: (spots) => [
                            for (final spot in spots)
                              LineTooltipItem(
                                '${shortDay(trend[spot.x.toInt().clamp(0, trend.length - 1)].day)}\n${formatInsightsDuration(l10n, spot.y.round())}',
                                AppType.chartTick.copyWith(
                                  color: tokens.onSurface,
                                ),
                              ),
                          ],
                        ),
                      ),
                      extraLinesData: ExtraLinesData(
                        horizontalLines: [
                          if (refLimit > 0)
                            HorizontalLine(
                              y: refLimit.toDouble(),
                              color: tokens.warn,
                              strokeWidth: 1.5,
                              dashArray: const [6, 4],
                            ),
                        ],
                      ),
                      lineBarsData: [
                        LineChartBarData(
                          spots: [
                            for (var i = 0; i < trend.length; i++)
                              FlSpot(i.toDouble(), trend[i].minutes.toDouble()),
                          ],
                          isCurved: isIos,
                          preventCurveOverShooting: true,
                          color: tokens.primary,
                          barWidth: isIos ? 3 : 2.5,
                          dotData: FlDotData(show: trend.length <= 14),
                          belowBarData: BarAreaData(
                            show: true,
                            gradient: isIos
                                ? LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      tokens.primary.withValues(alpha: 0.28),
                                      tokens.primary.withValues(alpha: 0.02),
                                    ],
                                  )
                                : null,
                            color: isIos
                                ? null
                                : tokens.primary.withValues(alpha: 0.12),
                          ),
                        ),
                      ],
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: false,
                        horizontalInterval: interval,
                      ),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(
                        topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        rightTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: axisWidth,
                            interval: interval,
                            getTitlesWidget: (value, _) => value <= 0
                                ? const SizedBox.shrink()
                                : Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: AppSpace.xs,
                                    ),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: Text(
                                        formatInsightsDuration(
                                          l10n,
                                          value.round(),
                                        ),
                                        style: AppType.chartTick,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: bottomReserved,
                            interval: 1,
                            getTitlesWidget: (value, meta) {
                              final idx = value.round();
                              final label = bottomLabels[idx];
                              if (label == null ||
                                  idx < 0 ||
                                  idx >= trend.length) {
                                return const SizedBox.shrink();
                              }
                              return SideTitleWidget(
                                axisSide: meta.axisSide,
                                space: AppSpace.xs,
                                fitInside: SideTitleFitInsideData.fromTitleMeta(
                                  meta,
                                  distanceFromEdge: 0,
                                ),
                                child: Text(
                                  label,
                                  style: AppType.chartTick,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (refLimit > 0) ...[
          const SizedBox(height: AppSpace.xs),
          ExcludeSemantics(
            child: Row(
              children: [
                Container(width: 14, height: 2, color: tokens.warn),
                const SizedBox(width: AppSpace.xs),
                Flexible(
                  child: Text(
                    '${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, refLimit)}',
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        if (largeText) ...[
          Text(
            l10n.insightsTrendDayList,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: AppSpace.xs),
          dayList,
        ] else
          ExpansionTile(
            key: const ValueKey('insightsTrendDayListControl'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            title: Semantics(
              button: true,
              child: Text(
                l10n.insightsTrendDayList,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            children: [dayList],
          ),
      ],
    );
  }
}

/// Chronological activity timeline (newest first) with expandable list.
class _InsightsTimelineList extends StatelessWidget {
  final String childId;
  final List<InsightsTimelineItem> items;
  final bool showAll;
  final VoidCallback onToggleShowAll;
  final ValueChanged<InsightsTimelineItem>? onItemTap;

  const _InsightsTimelineList({
    required this.childId,
    required this.items,
    required this.showAll,
    required this.onToggleShowAll,
    this.onItemTap,
  });

  static const int _initialCount = 8;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final visible = showAll ? items : items.take(_initialCount).toList();

    return Column(
      key: const ValueKey('insightsTimelineSection'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < visible.length; i++)
          _TimelineEntryRow(
            childId: childId,
            item: visible[i],
            isLast: i == visible.length - 1,
            onItemTap: onItemTap,
          ),
        if (items.length > _initialCount) ...[
          const SizedBox(height: AppSpace.xs),
          TextButton(
            key: const ValueKey('insightsTimelineToggle'),
            onPressed: onToggleShowAll,
            child: Text(
              showAll
                  ? l10n.insightsTimelineShowLess
                  : l10n.insightsTimelineShowAll(items.length),
            ),
          ),
        ],
      ],
    );
  }
}

/// What a timeline item is called: the site, the app, or the kind of event.
String insightsTimelineItemTitle(
  AppLocalizations l10n,
  InsightsTimelineItem item,
) =>
    switch (item.kind) {
      'blocked_web' || 'web' => ltrIsolateHost(item.title),
      'call' => l10n.insightsTimelineCall,
      'sms' => l10n.insightsTimelineSms,
      'lock_period' => l10n.insightsTimelineLocked,
      _ => ltrIsolate(item.title),
    };

/// The same item in one line for the closed row. A blocked site or a message to
/// check says so, because its name alone would read like ordinary activity.
String insightsTimelineSummary(
  AppLocalizations l10n,
  InsightsTimelineItem item,
) {
  final title = insightsTimelineItemTitle(l10n, item);
  return switch (item.kind) {
    'blocked_web' =>
      l10n.insightsItemWithKind(title, l10n.insightsTimelineBlockedSite),
    'social' =>
      l10n.insightsItemWithKind(title, l10n.insightsTimelineSocialConcern),
    _ => title,
  };
}

class _TimelineEntryRow extends StatelessWidget {
  final String childId;
  final InsightsTimelineItem item;
  final bool isLast;
  final ValueChanged<InsightsTimelineItem>? onItemTap;

  const _TimelineEntryRow({
    required this.childId,
    required this.item,
    required this.isLast,
    this.onItemTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final locale = context.localeName;

    final (
      IconData icon,
      Color tint,
      String? subtitle,
    ) = switch (item.kind) {
      'blocked_web' => (
          Icons.block,
          tokens.danger,
          l10n.insightsTimelineBlockedSite,
        ),
      'web' => (
          Icons.language_outlined,
          insightsCategoryColor(context, 'browsing'),
          l10n.insightsTimelineVisitedSite,
        ),
      'social' => (
          Icons.flag_outlined,
          item.severity == 'critical' ? tokens.danger : tokens.warn,
          l10n.insightsTimelineSocialConcern,
        ),
      'call' => (
          Icons.call_outlined,
          insightsCategoryColor(context, 'communication'),
          item.minutes != null
              ? formatInsightsDuration(l10n, item.minutes!)
              : null,
        ),
      'sms' => (
          Icons.sms_outlined,
          insightsCategoryColor(context, 'communication'),
          null,
        ),
      'lock_period' => (
          Icons.lock_outline,
          tokens.primary,
          item.minutes != null
              ? formatInsightsDuration(l10n, item.minutes!)
              : null,
        ),
      _ => (
          insightsCategoryIcon(item.category),
          insightsCategoryColor(context, item.category),
          item.minutes != null
              ? formatInsightsDuration(l10n, item.minutes!)
              : null,
        ),
    };

    final title = insightsTimelineItemTitle(l10n, item);
    final timeLabel = item.ts == null
        ? null
        : '${DateFormat.MMMd(locale).format(item.ts!.toLocal())} · ${phoneClockLabel(context, item.ts!)}';
    final targetRoute = insightsTimelineRoute(childId, item);
    final navigable = targetRoute != null;

    final rowContent = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Column(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 16, color: tint),
            ),
            if (!isLast)
              Container(
                width: 1.5,
                height: 20,
                margin: const EdgeInsets.only(top: AppSpace.xs),
                color: tokens.border.withValues(alpha: 0.5),
              ),
          ],
        ),
        const SizedBox(width: AppSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.bodyMedium,
                softWrap: true,
              ),
              if (subtitle != null)
                Text(
                  subtitle,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: tokens.onSurfaceVariant),
                ),
              if (timeLabel != null)
                _ResponsiveDotLine(
                  combined: timeLabel,
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: tokens.onSurfaceVariant),
                ),
            ],
          ),
        ),
        if (navigable) ...[
          const SizedBox(width: AppSpace.xs),
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Icon(
              Icons.chevron_right,
              size: 18,
              color: tokens.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );

    return Padding(
      key: ValueKey('timelineItem-${item.id}'),
      padding: EdgeInsets.only(bottom: isLast ? 0 : AppSpace.sm),
      child: navigable
          ? Material(
              color: Colors.transparent,
              child: Semantics(
                button: true,
                child: InkWell(
                  key: ValueKey('timelineTap-${item.id}'),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  onTap: () {
                    if (onItemTap != null) {
                      onItemTap!(item);
                    } else {
                      GoRouter.maybeOf(context)?.push(targetRoute);
                    }
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
                      child: rowContent,
                    ),
                  ),
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
              child: rowContent,
            ),
    );
  }
}

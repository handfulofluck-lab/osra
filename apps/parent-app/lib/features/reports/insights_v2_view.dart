import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// Sort modes for the Insights v2 per-category app breakdown (#1305 item 14).
enum InsightsSortMode { time, category }

/// True when the active theme targets iOS (enables richer Cupertino controls,
/// inset grouped cards, smooth gradient trend fill, and layered ring styling).
bool isCupertinoInsights(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.iOS;

/// Brightness-aware, distinct palette for the 7 Insights v2 categories.
Color insightsCategoryColor(BuildContext context, String category) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return switch (category) {
    'social' => isDark ? const Color(0xFFFF8A80) : const Color(0xFFD84315),
    'video' => isDark ? const Color(0xFF82B1FF) : const Color(0xFF1565C0),
    'games' => isDark ? const Color(0xFFCE93D8) : const Color(0xFF6A1B9A),
    'browsing' => isDark ? const Color(0xFF80CBC4) : const Color(0xFF00695C),
    'learning' => isDark ? const Color(0xFFA5D6A7) : const Color(0xFF2E7D32),
    'communication' => isDark ? const Color(0xFFFFD54F) : const Color(0xFF8D6E00),
    _ => isDark ? const Color(0xFFB0BEC5) : const Color(0xFF546E7A),
  };
}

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
  final Widget? webAndSocialFooter;

  const InsightsV2View({
    super.key,
    required this.insights,
    required this.days,
    required this.onDaysChanged,
    this.webAndSocialFooter,
  });

  @override
  State<InsightsV2View> createState() => _InsightsV2ViewState();
}

class _InsightsV2ViewState extends State<InsightsV2View> {
  String? _selectedCategory;
  InsightsSortMode _sortMode = InsightsSortMode.time;
  bool _showAllTimeline = false;

  @override
  void didUpdateWidget(covariant InsightsV2View oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedCategory != null &&
        !widget.insights.categories
            .any((c) => c.category == _selectedCategory)) {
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

    return ListView(
      key: const ValueKey('insightsV2List'),
      padding: EdgeInsets.symmetric(
        horizontal: isIos ? AppSpace.lg : AppSpace.lg,
        vertical: AppSpace.md,
      ),
      children: [
        _InsightsWindowSelector(
          days: widget.days,
          onChanged: widget.onDaysChanged,
        ),
        if (insights.isEmpty) ...[
          const SizedBox(height: AppSpace.xxl),
          Center(child: Text(l10n.noActivityDays(widget.days))),
        ] else ...[
        const SizedBox(height: AppSpace.md),
        _InsightsSurfaceCard(
          isIos: isIos,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.appUsage,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpace.xs),
              _ResponsiveDotLine(
                combined: l10n.totalAverage(
                  insights.totalAppMinutes,
                  insights.avgDailyMinutes,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.md),
        _InsightsLimitRingsSection(
          daily: insights.dailyRing,
          appRings: insights.appRings,
          isIos: isIos,
        ),
        if (insights.categories.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          _InsightsCategoryDonutCard(
            categories: insights.categories,
            totalMinutes: insights.totalAppMinutes,
            selectedCategory: _selectedCategory,
            onCategorySelected: _toggleCategory,
            isIos: isIos,
          ),
        ],
        if (insights.apps.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          _InsightsAppsSection(
            apps: filteredApps,
            categories: filteredCategories,
            totalMinutes: insights.totalAppMinutes,
            sortMode: _sortMode,
            onSortChanged: (mode) => setState(() => _sortMode = mode),
            isIos: isIos,
          ),
        ],
        if (insights.trend.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          _InsightsTrendCard(
            trend: insights.trend,
            avgDailyMinutes: insights.avgDailyMinutes,
            isIos: isIos,
          ),
        ],
        const SizedBox(height: AppSpace.md),
        _InsightsTimelineCard(
          items: insights.timeline,
          showAll: _showAllTimeline,
          onToggleShowAll: () =>
              setState(() => _showAllTimeline = !_showAllTimeline),
          isIos: isIos,
        ),
        if (widget.webAndSocialFooter != null) ...[
          const SizedBox(height: AppSpace.lg),
          widget.webAndSocialFooter!,
        ],
        ],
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
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: child,
      ),
    );
  }
}

/// Window selector (`7d` / `14d` / `30d`), Cupertino sliding pill on iPhone
/// and Material 3 SegmentedButton on Android.
class _InsightsWindowSelector extends StatelessWidget {
  final int days;
  final ValueChanged<int> onChanged;

  const _InsightsWindowSelector({
    required this.days,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isIos = isCupertinoInsights(context);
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
              child: Text(l10n.daysShort(7)),
            ),
            14: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.xs,
              ),
              child: Text(l10n.daysShort(14)),
            ),
            30: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: AppSpace.xs,
              ),
              child: Text(l10n.daysShort(30)),
            ),
          },
          onValueChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedButton<int>(
        key: const ValueKey('insightsWindowControl'),
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: 7, label: Text(l10n.daysShort(7))),
          ButtonSegment(value: 14, label: Text(l10n.daysShort(14))),
          ButtonSegment(value: 30, label: Text(l10n.daysShort(30))),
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

/// Custom circular ring painter for daily budget & per-app limit rings.
class LimitRingPainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final bool layeredHalo;

  const LimitRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
    this.layeredHalo = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.max(0.0, (math.min(size.width, size.height) - strokeWidth) / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, trackPaint);

    final clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0) return;

    final sweep = 2 * math.pi * clamped;
    if (layeredHalo) {
      final haloPaint = Paint()
        ..color = color.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth + 4
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, -math.pi / 2, sweep, false, haloPaint);
    }

    final fgPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, -math.pi / 2, sweep, false, fgPaint);
  }

  @override
  bool shouldRepaint(covariant LimitRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.layeredHalo != layeredHalo;
}

/// Semantic ring color: ok (<80%), warn (80-99%), danger (>=100%).
Color limitRingColor(AppTokens tokens, int used, int limit) {
  if (limit <= 0) return tokens.primary;
  final ratio = used / limit;
  if (ratio >= 1.0) return tokens.danger;
  if (ratio >= 0.8) return tokens.warn;
  return tokens.ok;
}

class _InsightsLimitRingsSection extends StatelessWidget {
  final InsightsDailyLimitRing daily;
  final List<InsightsAppLimitRing> appRings;
  final bool isIos;

  const _InsightsLimitRingsSection({
    required this.daily,
    required this.appRings,
    required this.isIos,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final effectiveLimit = daily.effectiveLimitMinutes;
    final ratio =
        effectiveLimit > 0 ? daily.usedMinutes / effectiveLimit : 0.0;
    final pct = effectiveLimit > 0 ? (ratio * 100).round() : 0;
    final ringColor = limitRingColor(tokens, daily.usedMinutes, effectiveLimit);
    final diff = effectiveLimit - daily.usedMinutes;

    return _InsightsSurfaceCard(
      cardKey: const ValueKey('insightsLimitRingsSection'),
      isIos: isIos,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.insightsLimitRingsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpace.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 300 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.4;
              final ringWidget = Semantics(
                label: effectiveLimit > 0
                    ? '${l10n.insightsDailyBudgetLabel}: ${l10n.insightsRingUsedOfLimit(daily.usedMinutes, effectiveLimit)}'
                    : l10n.insightsNoDailyLimit,
                child: SizedBox(
                  key: const ValueKey('dailyLimitRing'),
                  width: 84,
                  height: 84,
                  child: CustomPaint(
                    painter: LimitRingPainter(
                      progress: effectiveLimit > 0 ? ratio : 0.0,
                      color: ringColor,
                      trackColor: tokens.surfaceVariant,
                      strokeWidth: isIos ? 9 : 8,
                      layeredHalo: isIos,
                    ),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpace.sm),
                          child: Text(
                            effectiveLimit > 0
                                ? l10n.insightsSharePercent(pct)
                                : l10n.minutesShort(daily.usedMinutes),
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(
                                  color: ringColor,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );

              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.insightsDailyBudgetLabel,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    effectiveLimit > 0
                        ? l10n.insightsRingUsedOfLimit(
                            daily.usedMinutes,
                            effectiveLimit,
                          )
                        : l10n.insightsNoDailyLimit,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  if (effectiveLimit > 0) ...[
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      diff < 0
                          ? l10n.insightsRingOverLimit(-diff)
                          : l10n.insightsRingLeft(diff),
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: ringColor),
                    ),
                  ],
                  if (daily.bonusMinutes > 0) ...[
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      l10n.insightsBonusIncluded(daily.bonusMinutes),
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: tokens.primary),
                    ),
                  ],
                ],
              );

              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ringWidget,
                    const SizedBox(height: AppSpace.sm),
                    details,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ringWidget,
                  const SizedBox(width: AppSpace.lg),
                  Expanded(child: details),
                ],
              );
            },
          ),
          if (appRings.isNotEmpty) ...[
            const SizedBox(height: AppSpace.md),
            Divider(color: tokens.border.withValues(alpha: 0.4), height: 1),
            const SizedBox(height: AppSpace.md),
            Wrap(
              spacing: AppSpace.md,
              runSpacing: AppSpace.md,
              children: [
                for (final ring in appRings)
                  _AppLimitRingTile(ring: ring, isIos: isIos),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _AppLimitRingTile extends StatelessWidget {
  final InsightsAppLimitRing ring;
  final bool isIos;

  const _AppLimitRingTile({required this.ring, required this.isIos});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final ratio =
        ring.limitMinutes > 0 ? ring.usedMinutes / ring.limitMinutes : 0.0;
    final pct = ring.limitMinutes > 0 ? (ratio * 100).round() : 0;
    final color = limitRingColor(tokens, ring.usedMinutes, ring.limitMinutes);

    return ConstrainedBox(
      key: ValueKey('appLimitRing-${ring.packageId}'),
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 260),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CustomPaint(
              painter: LimitRingPainter(
                progress: ratio,
                color: color,
                trackColor: tokens.surfaceVariant,
                strokeWidth: isIos ? 6 : 5,
                layeredHalo: isIos,
              ),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.xs),
                    child: Text(
                      l10n.insightsSharePercent(pct),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ltrIsolate(ring.name),
                  style: Theme.of(context).textTheme.labelLarge,
                  softWrap: true,
                ),
                Text(
                  l10n.insightsRingUsedOfLimit(
                    ring.usedMinutes,
                    ring.limitMinutes,
                  ),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: tokens.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Interactive category donut chart + filter chips.
class _InsightsCategoryDonutCard extends StatelessWidget {
  final List<InsightsCategoryRollup> categories;
  final int totalMinutes;
  final String? selectedCategory;
  final ValueChanged<String?> onCategorySelected;
  final bool isIos;

  const _InsightsCategoryDonutCard({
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

    final centerTitle = selected != null
        ? insightsCategoryLabel(l10n, selected.category)
        : l10n.insightsAllCategories;
    final centerValue = selected != null
        ? l10n.minutesShort(selected.minutes)
        : l10n.minutesShort(totalMinutes);

    return _InsightsSurfaceCard(
      isIos: isIos,
      child: Column(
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
                      centerSpaceRadius: isIos ? 54 : 50,
                      sectionsSpace: isIos ? 3 : 2,
                      pieTouchData: PieTouchData(
                        enabled: true,
                        touchCallback: (event, response) {
                          if (!event.isInterestedForInteractions) return;
                          final idx = response?.touchedSection?.touchedSectionIndex;
                          if (idx != null && idx >= 0 && idx < categories.length) {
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
                  SizedBox(
                    width: 96,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            centerValue,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            centerTitle,
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(color: tokens.onSurfaceVariant),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              FilterChip(
                key: const ValueKey('categoryFilter-all'),
                selected: selectedCategory == null,
                label: Text(l10n.insightsAllCategories),
                onSelected: (_) => onCategorySelected(null),
              ),
              for (final cat in categories)
                FilterChip(
                  key: ValueKey('categoryFilter-${cat.category}'),
                  selected: selectedCategory == cat.category,
                  avatar: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: insightsCategoryColor(context, cat.category),
                      shape: BoxShape.circle,
                    ),
                  ),
                  label: Text(
                    '${insightsCategoryLabel(l10n, cat.category)} ${l10n.insightsSharePercent(cat.sharePct)}',
                  ),
                  onSelected: (_) => onCategorySelected(cat.category),
                ),
            ],
          ),
        ],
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

  const _InsightsAppsSection({
    required this.apps,
    required this.categories,
    required this.totalMinutes,
    required this.sortMode,
    required this.onSortChanged,
    required this.isIos,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;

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

    return _InsightsSurfaceCard(
      cardKey: const ValueKey('insightsAppsSection'),
      isIos: isIos,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.insightsAppsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpace.sm),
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
                    Row(
                      children: [
                        Icon(
                          insightsCategoryIcon(cat.category),
                          size: 18,
                          color: insightsCategoryColor(context, cat.category),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Text(
                            insightsCategoryLabel(l10n, cat.category),
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        Text(
                          l10n.minutesShort(cat.minutes),
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(color: tokens.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xs),
                    for (final app in cat.apps)
                      _AppUsageRow(
                        key: ValueKey('insightsCatAppRow-${cat.category}-${app.packageId}'),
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

  const _AppUsageRow({
    super.key,
    required this.app,
    required this.denominator,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final color = insightsCategoryColor(context, app.category);
    final share = (app.minutes / denominator).clamp(0.0, 1.0);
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
      l10n.minutesShort(app.minutes),
      style: Theme.of(context)
          .textTheme
          .labelMedium
          ?.copyWith(color: tokens.onSurfaceVariant),
    );

    return Padding(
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
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.xs),
            child: LinearProgressIndicator(
              value: share,
              minHeight: 6,
              backgroundColor: tokens.surfaceVariant,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
          if (app.dailyLimitMinutes != null) ...[
            const SizedBox(height: AppSpace.xxs),
            Text(
              l10n.insightsRingUsedOfLimit(
                app.todayMinutes,
                app.dailyLimitMinutes!,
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
    );
  }
}

/// Daily screen-time trend line chart with daily-limit dashed reference line.
class _InsightsTrendCard extends StatelessWidget {
  final List<InsightsTrendPoint> trend;
  final int avgDailyMinutes;
  final bool isIos;

  const _InsightsTrendCard({
    required this.trend,
    required this.avgDailyMinutes,
    required this.isIos,
  });

  static double _maxY(List<InsightsTrendPoint> points) {
    final peak = points.fold<int>(
      0,
      (m, p) => math.max(m, math.max(p.minutes, p.limitMinutes)),
    );
    return peak <= 0 ? 10 : peak * 1.15;
  }

  static double _axisWidth(BuildContext context, double maxY) {
    final painter = TextPainter(
      text: TextSpan(
        text: context.l10n.minutesShort(maxY.round()),
        style: AppType.chartTick,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    return painter.width.ceilToDouble() + AppSpace.sm;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final locale = context.localeName;
    final maxY = _maxY(trend);
    final interval = maxY / 2;
    final axisWidth = _axisWidth(context, maxY);
    final peak = trend.fold<int>(0, (m, p) => math.max(m, p.minutes));
    final refLimit = trend.isNotEmpty ? trend.last.limitMinutes : 0;

    final bottomIndices = <int>{
      0,
      if (trend.length > 2) trend.length ~/ 2,
      if (trend.length > 1) trend.length - 1,
    };

    String shortDay(String iso) {
      final d = DateTime.tryParse(iso);
      return d == null ? iso : DateFormat.MMMd(locale).format(d);
    }

    return _InsightsSurfaceCard(
      isIos: isIos,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.insightsTrendTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpace.xs),
          _ResponsiveDotLine(
            combined: l10n.insightsTrendPeakAndAvg(peak, avgDailyMinutes),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: tokens.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpace.md),
          SizedBox(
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
                          '${shortDay(trend[spot.x.toInt().clamp(0, trend.length - 1)].day)}\n${l10n.minutesShort(spot.y.round())}',
                          AppType.chartTick.copyWith(color: tokens.onSurface),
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
                      color: isIos ? null : tokens.primary.withValues(alpha: 0.12),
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
                          : Text(
                              l10n.minutesShort(value.toInt()),
                              style: AppType.chartTick,
                            ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 28,
                      interval: 1,
                      getTitlesWidget: (value, _) {
                        final idx = value.round();
                        if (!bottomIndices.contains(idx) ||
                            idx < 0 ||
                            idx >= trend.length) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: AppSpace.xs),
                          child: Text(
                            shortDay(trend[idx].day),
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
          if (refLimit > 0) ...[
            const SizedBox(height: AppSpace.xs),
            Row(
              children: [
                Container(width: 14, height: 2, color: tokens.warn),
                const SizedBox(width: AppSpace.xs),
                Flexible(
                  child: Text(
                    '${l10n.insightsTrendLimitLine}: ${l10n.minutesShort(refLimit)}',
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Chronological activity timeline (newest first) with expandable list.
class _InsightsTimelineCard extends StatelessWidget {
  final List<InsightsTimelineItem> items;
  final bool showAll;
  final VoidCallback onToggleShowAll;
  final bool isIos;

  const _InsightsTimelineCard({
    required this.items,
    required this.showAll,
    required this.onToggleShowAll,
    required this.isIos,
  });

  static const int _initialCount = 8;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final visible = showAll ? items : items.take(_initialCount).toList();

    return _InsightsSurfaceCard(
      cardKey: const ValueKey('insightsTimelineSection'),
      isIos: isIos,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.insightsTimelineTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpace.md),
          if (items.isEmpty)
            Text(
              l10n.insightsTimelineEmpty,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: tokens.onSurfaceVariant),
            )
          else ...[
            for (var i = 0; i < visible.length; i++)
              _TimelineEntryRow(
                item: visible[i],
                isLast: i == visible.length - 1,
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
        ],
      ),
    );
  }
}

class _TimelineEntryRow extends StatelessWidget {
  final InsightsTimelineItem item;
  final bool isLast;

  const _TimelineEntryRow({required this.item, required this.isLast});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final locale = context.localeName;

    final (IconData icon, Color tint, String title, String? subtitle) =
        switch (item.kind) {
      'blocked_web' => (
          Icons.block,
          tokens.danger,
          ltrIsolateHost(item.title),
          l10n.insightsTimelineBlockedSite,
        ),
      'web' => (
          Icons.language_outlined,
          insightsCategoryColor(context, 'browsing'),
          ltrIsolateHost(item.title),
          l10n.insightsTimelineVisitedSite,
        ),
      'social' => (
          Icons.flag_outlined,
          item.severity == 'critical' ? tokens.danger : tokens.warn,
          ltrIsolate(item.title),
          l10n.insightsTimelineSocialConcern,
        ),
      'call' => (
          Icons.call_outlined,
          insightsCategoryColor(context, 'communication'),
          l10n.insightsTimelineCall,
          item.minutes != null ? l10n.minutesShort(item.minutes!) : null,
        ),
      'sms' => (
          Icons.sms_outlined,
          insightsCategoryColor(context, 'communication'),
          l10n.insightsTimelineSms,
          null,
        ),
      'lock_period' => (
          Icons.lock_outline,
          tokens.primary,
          l10n.insightsTimelineLocked,
          item.minutes != null ? l10n.minutesShort(item.minutes!) : null,
        ),
      _ => (
          insightsCategoryIcon(item.category),
          insightsCategoryColor(context, item.category),
          ltrIsolate(item.title),
          item.minutes != null ? l10n.minutesShort(item.minutes!) : null,
        ),
    };

    final timeLabel = item.ts == null
        ? null
        : '${DateFormat.MMMd(locale).format(item.ts!.toLocal())} · ${DateFormat.Hm(locale).format(item.ts!.toLocal())}';

    return Padding(
      key: ValueKey('timelineItem-${item.id}'),
      padding: EdgeInsets.only(bottom: isLast ? 0 : AppSpace.md),
      child: Row(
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
                  Text(
                    timeLabel,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

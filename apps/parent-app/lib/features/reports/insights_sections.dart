import 'package:flutter/material.dart';

import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';
import 'insights_v2_view.dart' show isCupertinoInsights;

/// The parts of Insights that open in place from the list of details.
enum InsightsSection { timeline, apps, web, callsAndTexts, social }

/// Remembers which rows are open. The screen owns one, so a row the parent opened
/// stays open while another number of days loads.
class InsightsSectionControllers {
  final _controllers = {
    for (final section in InsightsSection.values)
      section: ExpansibleController(),
  };

  ExpansibleController operator [](InsightsSection section) =>
      _controllers[section]!;

  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
  }
}

/// The card that holds the named rows, with a thin line between them.
class InsightsSectionsCard extends StatefulWidget {
  final List<Widget> rows;

  const InsightsSectionsCard({super.key, required this.rows});

  @override
  State<InsightsSectionsCard> createState() => _InsightsSectionsCardState();
}

/// Kept alive while it is scrolled away, so a long open row does not reload.
class _InsightsSectionsCardState extends State<InsightsSectionsCard>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.rows.isEmpty) return const SizedBox.shrink();
    final tokens = context.tokens;
    final isIos = isCupertinoInsights(context);
    return Card(
      margin: EdgeInsets.zero,
      elevation: isIos ? 0 : tokens.elevationCard,
      color: tokens.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius:
            BorderRadius.circular(isIos ? AppRadius.lg : AppRadius.md),
        side: isIos
            ? BorderSide(
                color: tokens.border.withValues(alpha: 0.45),
                width: 0.5,
              )
            : BorderSide.none,
      ),
      child: Column(
        children: [
          for (final (i, row) in widget.rows.indexed) ...[
            if (i > 0)
              Divider(height: 1, color: tokens.border.withValues(alpha: 0.4)),
            row,
          ],
        ],
      ),
    );
  }
}

/// One named row with a one-line [summary]. With a [child] it opens in place, with
/// [onOpenPage] it leads to another page, and with neither the summary says it all.
class InsightsSectionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? summary;
  final Key? summaryKey;
  final ExpansibleController? controller;
  final Widget? child;
  final VoidCallback? onOpenPage;

  const InsightsSectionRow({
    super.key,
    required this.icon,
    required this.title,
    this.summary,
    this.summaryKey,
    this.controller,
    this.child,
    this.onOpenPage,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    // On a narrow phone with large text the icon would leave too little room for
    // whole words, so the name gets that space.
    final tight = isTightForWords(context);
    final leading = tight ? null : Icon(
            icon,
            color: tokens.primary,
            // A chart isn't turned around in Arabic and Urdu: its rising line would fall.
            textDirection: icon == Icons.show_chart ? TextDirection.ltr : null,
          );
    final titleText =
        Text(title, style: tight ? text.titleSmall : text.titleMedium);
    final padding = tight
        ? const EdgeInsetsDirectional.only(
            start: AppSpace.lg,
            end: AppSpace.xs,
          )
        : null;
    final subtitle = summary == null
        ? null
        : Text(
            summary!,
            key: summaryKey,
            style: text.bodyMedium?.copyWith(color: tokens.onSurfaceVariant),
          );
    if (child == null) {
      return ListTile(
        contentPadding: padding,
        leading: leading,
        title: titleText,
        subtitle: subtitle,
        trailing: onOpenPage == null
            ? null
            : Icon(Icons.chevron_right, color: tokens.onSurfaceVariant),
        onTap: onOpenPage,
      );
    }
    return ExpansionTile(
      tilePadding: padding,
      controller: controller,
      leading: leading,
      // The tile itself doesn't tell a screen reader that it can be tapped.
      title: Semantics(button: true, child: titleText),
      subtitle: subtitle,
      shape: const Border(),
      collapsedShape: const Border(),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      childrenPadding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.lg,
      ),
      children: [child!],
    );
  }
}

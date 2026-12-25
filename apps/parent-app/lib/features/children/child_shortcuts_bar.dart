import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';

/// One of the parent's main jobs on a child's page.
typedef ChildShortcut = ({String id, IconData icon, String label, String route});

/// How the shortcuts are drawn. The labels are always whole: a shape that would cut or break a word is not used.
enum ChildShortcutsShape {
  /// Four tiles side by side, icon above the label.
  row,

  /// Two by two, icon beside the label. For languages with long words and for narrow phones.
  grid,

  /// No room above the tabs (large text on a small phone, or a phone on its side): a menu in the top bar and buttons on Overview.
  compact,
}

List<ChildShortcut> childShortcuts(AppLocalizations l10n) => [
      (id: 'screenTimeButton', icon: Icons.hourglass_bottom, label: l10n.screenTime, route: 'screen-time'),
      (id: 'reportsButton', icon: Icons.insights, label: l10n.reportsTooltip, route: 'reports'),
      (id: 'searchSafetyButton', icon: Icons.saved_search_outlined, label: l10n.searchSafetyTooltip, route: 'searches'),
      (id: 'editRulesButton', icon: Icons.tune, label: l10n.editRules, route: 'rules'),
    ];

const double _gap = AppSpace.sm;
const double _rowIcon = 26;
const double _gridIcon = 24;
const double _tilePadding = AppSpace.xs;

/// The shape and height that fit [context]'s width, language and text size.
@immutable
class ChildShortcutsLayout {
  final ChildShortcutsShape shape;

  /// Height of one tile; 0 when [shape] is compact.
  final double tileHeight;

  const ChildShortcutsLayout._(this.shape, this.tileHeight);

  /// Height above the tabs, outer padding included.
  double get height => switch (shape) {
        ChildShortcutsShape.row => tileHeight + AppSpace.md,
        ChildShortcutsShape.grid => tileHeight * 2 + _gap + AppSpace.md,
        ChildShortcutsShape.compact => 0,
      };

  static ChildShortcutsLayout of(BuildContext context) {
    final media = MediaQuery.of(context);
    // A phone on its side: a pinned header this tall would leave little of the page.
    if (media.size.height < 480) return const ChildShortcutsLayout._(ChildShortcutsShape.compact, 0);
    final labels = [for (final s in childShortcuts(context.l10n)) s.label];
    final width = media.size.width - media.padding.horizontal - 2 * AppSpace.lg;

    final row = _labelHeight(context, labels, (width - 3 * _gap) / 4 - 2 * _tilePadding);
    if (row != null) {
      return ChildShortcutsLayout._(
          ChildShortcutsShape.row, math.max(72, row + _rowIcon + AppSpace.xs + 2 * AppSpace.sm));
    }
    final grid = _labelHeight(
        context, labels, (width - _gap) / 2 - _gridIcon - AppSpace.sm - 2 * AppSpace.md);
    if (grid != null) {
      final layout = ChildShortcutsLayout._(
          ChildShortcutsShape.grid, math.max(kMinInteractiveDimension, grid + 2 * AppSpace.sm));
      // The page below the header must stay usable.
      if (layout.height <= media.size.height * 0.25) return layout;
    }
    return const ChildShortcutsLayout._(ChildShortcutsShape.compact, 0);
  }

  /// Height of the tallest label in at most two lines of [maxWidth], or null when one needs a third line or a
  /// broken word.
  static double? _labelHeight(BuildContext context, List<String> labels, double maxWidth) {
    var tallest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: DefaultTextStyle.of(context).style.merge(_labelStyle(context))),
        maxLines: 2,
        textAlign: TextAlign.center,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(0, maxWidth));
      final fits = !painter.didExceedMaxLines && painter.minIntrinsicWidth <= maxWidth;
      tallest = math.max(tallest, painter.height);
      painter.dispose();
      if (!fits) return null;
    }
    return tallest.ceilToDouble();
  }
}

TextStyle? _labelStyle(BuildContext context) => Theme.of(context).textTheme.labelMedium;

/// The bottom of a child's top bar: the parent's main jobs with their names, then the tabs.
class ChildShortcutsBar extends StatelessWidget implements PreferredSizeWidget {
  final String childId;
  final ChildShortcutsLayout layout;
  final FadingScrollableTabBar tabs;

  const ChildShortcutsBar({super.key, required this.childId, required this.layout, required this.tabs});

  @override
  Size get preferredSize => Size.fromHeight(tabs.preferredSize.height + layout.height);

  @override
  Widget build(BuildContext context) {
    if (layout.shape == ChildShortcutsShape.compact) return tabs;
    final tiles = [for (final s in childShortcuts(context.l10n)) Expanded(child: _tile(context, s))];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, 0, AppSpace.lg, AppSpace.md),
          child: layout.shape == ChildShortcutsShape.row
              ? Row(spacing: _gap, children: tiles)
              : Column(spacing: _gap, children: [
                  Row(spacing: _gap, children: tiles.sublist(0, 2)),
                  Row(spacing: _gap, children: tiles.sublist(2)),
                ]),
        ),
        tabs,
      ],
    );
  }

  Widget _tile(BuildContext context, ChildShortcut shortcut) {
    final tokens = context.tokens;
    final radius = BorderRadius.circular(AppRadius.lg);
    final row = layout.shape == ChildShortcutsShape.row;
    final label = Text(
      shortcut.label,
      maxLines: 2,
      textAlign: row ? TextAlign.center : TextAlign.start,
      style: _labelStyle(context)?.copyWith(color: tokens.onPrimaryContainer),
    );
    final icon = Icon(shortcut.icon, size: row ? _rowIcon : _gridIcon, color: tokens.onPrimaryContainer);
    return Semantics(
      button: true,
      child: Material(
        color: tokens.primaryContainer,
        borderRadius: radius,
        child: InkWell(
          key: ValueKey(shortcut.id),
          borderRadius: radius,
          onTap: () => context.push('/child/$childId/${shortcut.route}'),
          child: SizedBox(
            height: layout.tileHeight,
            child: row
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: _tilePadding, vertical: AppSpace.sm),
                    child: Column(children: [
                      icon,
                      const SizedBox(height: AppSpace.xs),
                      Expanded(child: Center(child: label)),
                    ]),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                    child: Row(children: [
                      icon,
                      const SizedBox(width: AppSpace.sm),
                      Expanded(child: label),
                    ]),
                  ),
          ),
        ),
      ),
    );
  }
}

/// The same shortcuts as a menu, for [ChildShortcutsShape.compact].
class ChildShortcutsMenu extends StatelessWidget {
  final String childId;
  const ChildShortcutsMenu({super.key, required this.childId});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        key: const ValueKey('childActionsMenu'),
        onSelected: (route) => context.push('/child/$childId/$route'),
        itemBuilder: (_) => [
          for (final s in childShortcuts(context.l10n))
            PopupMenuItem(
              value: s.route,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(s.icon),
                  const SizedBox(width: AppSpace.sm),
                  Flexible(child: Text(s.label)),
                ],
              ),
            ),
        ],
      );
}

/// The same shortcuts as full-width buttons on Overview, for [ChildShortcutsShape.compact].
class ChildShortcutsList extends StatelessWidget {
  final String childId;
  const ChildShortcutsList({super.key, required this.childId});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpace.sm,
        children: [
          for (final s in childShortcuts(context.l10n))
            FilledButton.tonalIcon(
              key: ValueKey('overview-${s.id}'),
              onPressed: () => context.push('/child/$childId/${s.route}'),
              icon: Icon(s.icon),
              label: Text(s.label, textAlign: TextAlign.center),
            ),
        ],
      );
}

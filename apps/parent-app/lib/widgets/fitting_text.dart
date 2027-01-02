import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// Shared parts that show a whole text where Flutter's own would end it with "…" or cut it.
///
/// Each one looks exactly like the Flutter widget as long as the text fits, and changes only when it does not:
/// in a longer language, or at a larger text size.

/// Flutter shows an app bar title at no more than this scale; the measurement has to use the same.
const double _titleMaxScale = 1.34;

TextPainter _layOut(BuildContext context, String text, TextStyle? style, {TextScaler? scaler, double? width}) =>
    TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      textScaler: scaler ?? MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width ?? double.infinity);

/// Whether [text] stands on one line of [width] in the reader's language and text size.
bool fitsOnOneLine(BuildContext context, String text, TextStyle? style, double width) {
  final painter = _layOut(context, text, style);
  final fits = painter.width <= width;
  painter.dispose();
  return fits;
}

/// Whether the reader's text is large enough that things side by side need to go below each other.
bool isLargeText(BuildContext context) => MediaQuery.textScalerOf(context).scale(16) >= 16 * 1.3;

/// An [AppBar] whose title goes on to a second or third line instead of ending in "…".
///
/// Flutter cuts a long title because the bar has a fixed height. This one measures the title in the reader's
/// language and text size and makes the bar as tall as the title needs. A title that fits on one line gets
/// the usual bar. [subtitle] stands below it in small letters. [actions] are icon buttons.
AppBar fittingAppBar(
  BuildContext context, {
  required String title,
  String? subtitle,
  Widget? leading,
  bool automaticallyImplyLeading = true,
  List<Widget> actions = const [],
}) {
  final theme = Theme.of(context);
  final style = theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge;
  final hasLeading = leading != null || (automaticallyImplyLeading && (ModalRoute.of(context)?.impliesAppBarDismissal ?? false));
  final safe = MediaQuery.paddingOf(context);
  final width = MediaQuery.sizeOf(context).width -
      safe.horizontal -
      (hasLeading ? kToolbarHeight : 0) -
      actions.length * kMinInteractiveDimension -
      2 * NavigationToolbar.kMiddleSpacing;
  final subtitleStyle = theme.textTheme.bodySmall;
  (int, double) measure(String text, TextStyle? style) {
    final painter = _layOut(
      context,
      text,
      style,
      scaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: _titleMaxScale),
      width: math.max(width, 0),
    );
    final size = (painter.computeLineMetrics().length, painter.height);
    painter.dispose();
    return size;
  }

  final (titleLines, titleHeight) = measure(title, style);
  final (subtitleLines, subtitleHeight) = subtitle == null ? (0, 0.0) : measure(subtitle, subtitleStyle);
  final severalLines = titleLines > 1 || subtitleLines > 1;
  final needed = titleHeight + subtitleHeight;
  final height = severalLines || needed > kToolbarHeight ? math.max(kToolbarHeight, needed + AppSpace.lg) : kToolbarHeight;
  Text whole(String text, [TextStyle? style]) =>
      severalLines ? Text(text, style: style, softWrap: true, overflow: TextOverflow.visible) : Text(text, style: style);
  return AppBar(
    toolbarHeight: height.ceilToDouble(),
    leading: leading,
    automaticallyImplyLeading: automaticallyImplyLeading,
    title: subtitle == null
        ? whole(title)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [whole(title), whole(subtitle, subtitleStyle)],
          ),
    actions: actions.isEmpty ? null : actions,
  );
}

/// Room above a field at large text. Once the field is filled in, its name stands on the frame, half of it outside.
const double _roomForNameOnFrame = AppSpace.sm;

/// The name of a text field: inside the field when it fits there on one line, above it when it does not.
///
/// Flutter keeps `InputDecoration.labelText` and `hintText` on one line and ends them in "…". [builder] gets
/// the label to put in its decoration, or null when the label stands above. Above, it is hidden from screen
/// readers and given to the field instead, so it is read once and on the field.
class FittingLabel extends StatelessWidget {
  const FittingLabel({
    super.key,
    required this.label,
    required this.builder,
    this.iconsInField = 0,
    this.width,
    this.alwaysAbove = false,
    this.form = const [],
  });

  final String label;
  final Widget Function(BuildContext context, String? labelInField) builder;

  /// Icons at the start or end of the field, which take room from the label.
  final int iconsInField;

  /// Width of the field. Needed inside a dialog, where a widget may not measure its own; see [dialogFieldWidth].
  final double? width;

  /// Places the label above the field regardless of width (e.g. inside an [AlertDialog] whose intrinsic width
  /// can be narrower than [dialogFieldWidth]).
  final bool alwaysAbove;

  /// The names of all fields of this form, each with its number of icons. When one of them has to stand above its
  /// field, all do, so that a form never has one name inside and the next one above.
  final List<(String, int)> form;

  /// Width of a field that fills an [AlertDialog] with Flutter's usual margins.
  static double dialogFieldWidth(BuildContext context) {
    // An AlertDialog's own padding goes from 24 down to 8 as the text grows to 200 %.
    final scale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 2.0);
    final padding = AppSpace.xl * (1 - (scale - 1) * 2 / 3);
    return math.max(
      0,
      MediaQuery.sizeOf(context).width - MediaQuery.viewInsetsOf(context).horizontal -
          (DialogTheme.of(context).insetPadding ?? const EdgeInsets.symmetric(horizontal: 40)).horizontal -
          2 * padding,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (alwaysAbove) return _build(context, 0);
    final width = this.width;
    if (width != null) return _build(context, width);
    return LayoutBuilder(builder: (context, constraints) => _build(context, constraints.maxWidth));
  }

  Widget _build(BuildContext context, double width) {
    final theme = Theme.of(context).textTheme;
    bool fits(String name, int icons) =>
        fitsOnOneLine(context, name, theme.bodyLarge, width - 2 * AppSpace.md - icons * kMinInteractiveDimension);
    final inside = !alwaysAbove && fits(label, iconsInField) && form.every((field) => fits(field.$1, field.$2));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!inside)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: ExcludeSemantics(child: Text(label, style: theme.titleSmall)),
          )
        else if (isLargeText(context))
          const SizedBox(height: _roomForNameOnFrame),
        // The key keeps the field, its cursor and its keyboard when the label moves (phone turned, text enlarged).
        KeyedSubtree(
          key: const ValueKey('fittingLabelField'),
          child: Semantics(label: inside ? null : label, child: builder(context, inside ? label : null)),
        ),
      ],
    );
  }
}

/// A [DropdownButtonFormField] as tall as its chosen value needs, on as many lines as that takes.
///
/// Flutter's dense dropdown gives the value one line exactly as tall as Latin letters, which cuts Arabic and
/// Urdu at any text size and every second line. At normal text this one has the same height as Flutter's.
class FittingDropdown<T> extends StatelessWidget {
  const FittingDropdown({super.key, required this.label, required this.value, required this.items, required this.onChanged});

  /// Null when the name stands above the field; see [FittingLabel].
  final String? label;
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;

  @override
  Widget build(BuildContext context) {
    // A dropdown that is not dense makes each value at least 48 high. The usual field is one 24 line with 16
    // above and below it, so what the 48 already gives comes off the margin.
    final line = MediaQuery.textScalerOf(context).scale(16) * 1.5;
    final margin = (AppSpace.lg - (kMinInteractiveDimension - line) / 2).clamp(AppSpace.xs, AppSpace.lg);
    return DropdownButtonFormField<T>(
      initialValue: value,
      isExpanded: true,
      isDense: false,
      itemHeight: null,
      decoration: InputDecoration(
        labelText: label,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
        contentPadding: EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: margin),
      ),
      items: items,
      // Flutter makes the field as tall as its tallest choice, also when a shorter one is chosen.
      selectedItemBuilder: (_) => [for (final item in items) item.value == value ? item : const SizedBox.shrink()],
      onChanged: onChanged,
    );
  }
}

/// A [Text] that wraps between words, never inside one.
///
/// With large text on a narrow phone the longest word can need more room than a line has, and Flutter then breaks
/// it in the middle. Here the whole text gets just small enough for that word. [textKey] goes to the [Text].
class WholeWordText extends StatelessWidget {
  const WholeWordText(this.text, {super.key, this.textKey, this.style});

  final String text;
  final Key? textKey;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final full = DefaultTextStyle.of(context).style.merge(style);
        var widest = 0.0;
        // Words joined by a no-break space stay on one line, so they count as one.
        for (final word in text.split(RegExp(r'[ \n]+'))) {
          final painter = _layOut(context, word, full);
          widest = math.max(widest, painter.width);
          painter.dispose();
        }
        final size = full.fontSize;
        // One percent less, because the width of letters does not shrink exactly in step with their size.
        final fitted = size == null || widest <= constraints.maxWidth
            ? style
            : full.copyWith(fontSize: size * constraints.maxWidth / widest * 0.99);
        return Text(text, key: textKey, style: fitted);
      });
}

/// Gives dialogs the width a large text needs: from 130 % text up, a dialog leaves 12 beside it instead of 40.
///
/// On a small phone the usual margins leave so little room that single words split in the middle.
///
/// Filled, raised and outlined buttons get room above and below their text. Flutter gives them none, so a second
/// line touches the edge. Urdu gets twice as much, because its letters reach below their line.
class LargeTextTheme extends StatelessWidget {
  const LargeTextTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final urdu = Localizations.maybeLocaleOf(context)?.languageCode == 'ur';
    Widget centred(BuildContext context, Set<WidgetState> states, Widget? child) =>
        DefaultTextStyle.merge(textAlign: TextAlign.center, child: child ?? const SizedBox.shrink());
    final button = ButtonStyle(
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10, vertical: urdu ? AppSpace.lg : AppSpace.sm)),
      // A name on two or three lines: in half circles, its first and last words would stand on the curve.
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.lg))),
      foregroundBuilder: centred,
    );
    return Theme(
      data: isLargeText(context)
          ? theme.copyWith(
              filledButtonTheme: FilledButtonThemeData(style: button.merge(theme.filledButtonTheme.style)),
              elevatedButtonTheme: ElevatedButtonThemeData(style: button.merge(theme.elevatedButtonTheme.style)),
              outlinedButtonTheme: OutlinedButtonThemeData(style: button.merge(theme.outlinedButtonTheme.style)),
              textButtonTheme: TextButtonThemeData(style: ButtonStyle(foregroundBuilder: centred).merge(theme.textButtonTheme.style)),
              // Choices beside each other, such as "Sound" and "Silent": Flutter keeps them as tall as at normal text.
              segmentedButtonTheme: SegmentedButtonThemeData(
                style: ButtonStyle(
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: urdu ? AppSpace.lg : AppSpace.sm),
                  ),
                  // In half circles, the first and last word would stand right at the curve.
                  shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md))),
                ).merge(theme.segmentedButtonTheme.style),
              ),
              // Rows with a picture or a switch leave the words more room.
              listTileTheme: theme.listTileTheme.copyWith(
                horizontalTitleGap: AppSpace.sm,
                contentPadding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
              ),
              // A message's button below its words, not beside them.
              snackBarTheme: theme.snackBarTheme.copyWith(actionOverflowThreshold: 0),
              dialogTheme: theme.dialogTheme.copyWith(
                insetPadding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.xl),
                // As wide as a phone allows: a dialog is otherwise as narrow as its title, and cuts longer field names.
                constraints: const BoxConstraints(minWidth: 400),
                // Still the largest words of the dialog, and long ones such as "Automutilation" stay whole.
                titleTextStyle: (theme.dialogTheme.titleTextStyle ?? theme.textTheme.headlineSmall)?.copyWith(fontSize: 18),
              ),
            )
          : theme,
      child: child,
    );
  }
}

/// A [Chip] whose name goes on to more lines when it does not fit on one. Where it fits, it is Flutter's own chip.
///
/// Flutter keeps the name on one line and cuts it at the chip's edge.
class WholeNameChip extends StatelessWidget {
  const WholeNameChip(this.name, {super.key, this.icon, this.style, this.color, this.side});

  final String name;
  final IconData? icon;
  final TextStyle? style;
  final Color? color;
  final BorderSide? side;

  static const double _iconSize = 16;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final theme = Theme.of(context);
        final icon = this.icon == null ? null : Icon(this.icon, size: _iconSize);
        Chip chip({Widget? avatar, EdgeInsets? padding, EdgeInsets? labelPadding, required Widget label}) => Chip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: color,
              side: side,
              avatar: avatar,
              padding: padding,
              labelPadding: labelPadding,
              label: label,
            );

        final painter = _layOut(context, name, theme.textTheme.labelLarge?.merge(style) ?? style);
        // Flutter's chip: its border, 8 at each edge, 8 beside the name (4 at 200 % text), and an icon box as wide as the
        // line is tall.
        final besideName = (12 - MediaQuery.textScalerOf(context).scale(14) / 14 * 4).clamp(4, 8);
        final iconBox = icon == null ? 0 : math.max(_iconSize, painter.height);
        final fits = painter.width + iconBox + 2 * ((side?.width ?? 1) + AppSpace.sm + besideName) <= constraints.maxWidth;
        painter.dispose();
        if (fits) return chip(avatar: icon, label: Text(name, style: style));

        // "WhatsApp (second copy)" goes on to the next line at the bracket. Broken inside it, Arabic and Urdu would show
        // the closing bracket on the wrong side.
        final lines = name.replaceAllMapped(RegExp(r'\([^)]*\)'), (m) => m[0]!.replaceAll(' ', '\u00A0'));
        // Flutter measures the name without the margins and the icon, so here they belong to the name.
        return chip(
          padding: EdgeInsets.zero,
          labelPadding: EdgeInsets.zero,
          label: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  IconTheme.merge(data: IconThemeData(color: theme.colorScheme.primary), child: icon),
                  const SizedBox(width: AppSpace.sm),
                ],
                Flexible(child: Text(lines, style: style, softWrap: true, maxLines: 6)),
              ],
            ),
          ),
        );
      });
}

/// A chip whose name may take two lines at large text, where Flutter's own chip cuts it.
class FittingChip extends StatelessWidget {
  const FittingChip(this.name, {super.key});

  final String name;

  @override
  Widget build(BuildContext context) {
    final large = isLargeText(context);
    final text = Text(
      name,
      softWrap: true,
      maxLines: large ? 4 : 1,
      style: Theme.of(context).textTheme.bodySmall,
    );
    if (!large) return Chip(visualDensity: VisualDensity.compact, label: text);
    // Flutter measures the name without the chip's own margins, so here they belong to the name.
    return Chip(
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      labelPadding: EdgeInsets.zero,
      label: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.xs),
        child: text,
      ),
    );
  }
}

/// A [ChoiceChip] whose name may take two lines at large text, where Flutter's own chip cuts it.
class FittingChoiceChip extends StatelessWidget {
  const FittingChoiceChip(this.name, {super.key, required this.selected, required this.onSelected});

  final String name;
  final bool selected;
  final ValueChanged<bool>? onSelected;

  @override
  Widget build(BuildContext context) {
    if (!isLargeText(context)) return ChoiceChip(label: Text(name), selected: selected, onSelected: onSelected);
    // Flutter measures the name without the check mark and the chip's own margins, so here they are part of it.
    return ChoiceChip(
      showCheckmark: false,
      padding: EdgeInsets.zero,
      labelPadding: EdgeInsets.zero,
      label: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) const Padding(padding: EdgeInsetsDirectional.only(end: AppSpace.sm), child: Icon(Icons.check, size: 18)),
            Flexible(child: Text(name, softWrap: true, maxLines: 4)),
          ],
        ),
      ),
      selected: selected,
      onSelected: onSelected,
    );
  }
}

/// A switch with its name and an explanation. At large text the name stands above the switch, over the whole
/// width, because beside it a long word would break. A screen reader reads all of it as one switch.
class FittingSwitchTile extends StatelessWidget {
  const FittingSwitchTile({
    super.key,
    this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.contentPadding,
    this.adaptive = false,
  });

  final Key? switchKey;
  final String title;
  final Text subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry? contentPadding;

  /// Whether an iPhone shows its own kind of switch.
  final bool adaptive;

  @override
  Widget build(BuildContext context) {
    final large = isLargeText(context);
    final theme = Theme.of(context);
    final name = large
        ? DefaultTextStyle.merge(
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            child: subtitle,
          )
        : Text(title);
    final tile = (adaptive ? SwitchListTile.adaptive : SwitchListTile.new)(
      key: switchKey,
      contentPadding: large ? EdgeInsets.zero : contentPadding,
      title: name,
      subtitle: large ? null : subtitle,
      value: value,
      onChanged: onChanged,
    );
    if (!large) return tile;
    return MergeSemantics(
      child: Padding(
        padding: contentPadding ?? const EdgeInsets.symmetric(horizontal: AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(title, style: theme.textTheme.bodyLarge), tile],
        ),
      ),
    );
  }
}

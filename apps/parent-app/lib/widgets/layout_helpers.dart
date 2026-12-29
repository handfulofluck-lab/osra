import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../theme/app_tokens.dart';
import 'fitting_text.dart';

/// A narrow phone with large text: a picture beside the words leaves too little room for whole words.
bool isTightForWords(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 360 && MediaQuery.textScalerOf(context).scale(1) > 1.3;

/// A dialog title that grows less than the text under it where words are tight, as Flutter's app bar titles
/// do. It is still the largest text of the dialog, and its long words stay whole.
///
/// An Urdu letter such as "ک" reaches past the start of its line and above it. At large text that would cross the
/// edge of the dialog, so there the title gets room on both sides.
class FittingDialogTitle extends StatelessWidget {
  const FittingDialogTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      title,
      textScaler: isTightForWords(context) ? MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5) : null,
    );
    final urdu = Localizations.maybeLocaleOf(context)?.languageCode == 'ur';
    if (!urdu || !isLargeText(context)) return text;
    return Padding(padding: const EdgeInsetsDirectional.only(start: AppSpace.md, top: AppSpace.sm), child: text);
  }
}

/// Shows [segmented], or [wrapped] when the choices with these [labels] don't fit side by side: a row that
/// has to be pushed sideways hides a choice without saying so.
class SegmentsOrWrap extends StatelessWidget {
  const SegmentsOrWrap({super.key, required this.labels, required this.segmented, required this.wrapped});

  final List<String> labels;
  final Widget segmented;
  final Widget wrapped;

  /// The space beside a label: the button's own side padding and its border.
  static const _beside = 2 * 12.0 + 2;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge;
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
    var widest = 0.0;
    for (final label in labels) {
      painter
        ..text = TextSpan(text: label, style: style)
        ..layout();
      widest = math.max(widest, painter.width);
    }
    painter.dispose();
    // Every segment is as wide as the widest one.
    final needed = labels.length * (widest + _beside);
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: needed <= constraints.maxWidth ? segmented : wrapped,
      ),
    );
  }
}

/// Formats a device's platform and optional OS version into a clean,
/// human-readable label (for example `Android 14` or `iOS 17.4`).
/// The version belongs to the system, so it is "iOS"; without one the device is an "iPhone".
/// A computer sends its version as `Microsoft Windows NT 10.0.19045.0`, so it reads `Windows 10` ([windowsName]).
/// Returns the version alone or an empty string when [platform] is blank so no
/// untranslated fallback word is introduced in code.
String formatDevicePlatformLabel(String platform, String osVersion) {
  final trimmedPlatform = platform.trim();
  final normalized = trimmedPlatform.toLowerCase();
  if (normalized == 'windows') return windowsName(osVersion);
  final String base;
  if (normalized == 'android') {
    base = 'Android';
  } else if (normalized == 'ios') {
    base = osVersion.trim().isEmpty ? 'iPhone' : 'iOS';
  } else if (normalized == 'macos') {
    base = 'macOS';
  } else {
    base = trimmedPlatform;
  }

  final trimmedVersion = osVersion.trim();
  if (base.isNotEmpty && trimmedVersion.isNotEmpty) {
    return '$base $trimmedVersion';
  }
  if (base.isNotEmpty) {
    return base;
  }
  return trimmedVersion;
}

final _windowsVersion = RegExp(r'\b10\.0\.(\d{4,6})(?:\.\d+)?\b');

/// The number Windows gives itself, `10.0.19045`, out of whatever the computer sent; null without one.
String? windowsBuildNumber(String osVersion) {
  final build = _windowsVersion.firstMatch(osVersion)?.group(1);
  return build == null ? null : '10.0.$build';
}

/// `Windows 10` or `Windows 11`. Both call themselves 10.0, and only the build tells them apart: 11 begins at 22000.
/// Without a build it is `Windows`: a guess would be wrong on half of the computers.
String windowsName(String osVersion) {
  final build = windowsBuildNumber(osVersion);
  if (build == null) return 'Windows';
  return int.parse(build.split('.').last) >= 22000 ? 'Windows 11' : 'Windows 10';
}

/// A label/value pair that keeps [label] intact and lays [value] out beside
/// it when space permits, or cleanly wraps [value] onto the next line without
/// using `LayoutBuilder` (safe inside `IntrinsicHeight` and `AlertDialog`).
class LabelValueRow extends StatelessWidget {
  const LabelValueRow({
    super.key,
    required this.label,
    required this.value,
    this.labelStyle,
    this.valueStyle,
    this.gap = AppSpace.md,
    this.onValueTap,
  });

  final String label;
  final String value;
  final TextStyle? labelStyle;
  final TextStyle? valueStyle;
  final double gap;
  final VoidCallback? onValueTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        runAlignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: gap,
        runSpacing: AppSpace.xxs,
        children: [
          Text(
            label,
            style: labelStyle ?? textTheme.bodySmall,
            softWrap: true,
          ),
          onValueTap != null
              ? TextButton(
                  onPressed: onValueTap,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 48),
                  ),
                  child: Text(value, style: valueStyle),
                )
              : Text(
                  value,
                  style: valueStyle ?? textTheme.bodyMedium,
                ),
        ],
      ),
    );
  }
}

/// Wraps a [TabBar] and fades the leading/trailing edges via [ShaderMask] when
/// horizontal scroll extent remains in that direction, while keeping all tab
/// pointer hit-testing intact.
class FadingScrollableTabBar extends StatefulWidget
    implements PreferredSizeWidget {
  const FadingScrollableTabBar({
    super.key,
    required this.tabBar,
  });

  /// Computes a [Tab] height from the scaled tab label metrics so tabs never
  /// clip vertically at large accessibility text scales (e.g. 200%–310%).
  static double tabHeightFor(BuildContext context, Iterable<String> labels) {
    final theme = Theme.of(context);
    final labelStyle =
        theme.tabBarTheme.labelStyle ?? theme.textTheme.titleSmall;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double maxTextHeight = 0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        maxLines: 1,
        textDirection: direction,
        textScaler: scaler,
      )..layout();
      if (painter.height > maxTextHeight) {
        maxTextHeight = painter.height;
      }
      painter.dispose();
    }
    return math.max(46.0, maxTextHeight + AppSpace.md).ceilToDouble();
  }

  /// Builds [Tab] widgets sized cleanly for the current [MediaQuery.textScalerOf].
  static List<Widget> scaledTabs(BuildContext context, List<String> labels) {
    final height = tabHeightFor(context, labels);
    return [for (final label in labels) Tab(height: height, text: label)];
  }

  final TabBar tabBar;

  @override
  Size get preferredSize => tabBar.preferredSize;

  @override
  State<FadingScrollableTabBar> createState() => _FadingScrollableTabBarState();
}

class _FadingScrollableTabBarState extends State<FadingScrollableTabBar> {
  bool _showStartFade = false;
  bool _showEndFade = false;

  @override
  void initState() {
    super.initState();
    if (widget.tabBar.isScrollable) {
      _scheduleInspectScrollable();
    }
  }

  @override
  void didUpdateWidget(covariant FadingScrollableTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.tabBar.isScrollable) {
      _showStartFade = false;
      _showEndFade = false;
    } else if (widget.tabBar != oldWidget.tabBar) {
      _scheduleInspectScrollable();
    }
  }

  void _scheduleInspectScrollable() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inspectScrollable();
    });
  }

  void _inspectScrollable() {
    ScrollableState? found;
    void visitor(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is ScrollableState) {
        found = element.state as ScrollableState;
        return;
      }
      element.visitChildren(visitor);
    }

    context.visitChildElements(visitor);
    final position = found?.position;
    if (position != null && position.hasContentDimensions) {
      _updateFromMetrics(position);
    }
  }

  void _updateFromMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.horizontal) return;
    final nextStart = metrics.extentBefore > 0.5;
    final nextEnd = metrics.extentAfter > 0.5;
    if (nextStart == _showStartFade && nextEnd == _showEndFade) return;
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (nextStart != _showStartFade || nextEnd != _showEndFade) {
          setState(() {
            _showStartFade = nextStart;
            _showEndFade = nextEnd;
          });
        }
      });
    } else {
      setState(() {
        _showStartFade = nextStart;
        _showEndFade = nextEnd;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textDirection = Directionality.of(context);
    Widget content = widget.tabBar;
    if (_showStartFade || _showEndFade) {
      final colors = <Color>[
        if (_showStartFade) Colors.transparent else Colors.white,
        Colors.white,
        Colors.white,
        if (_showEndFade) Colors.transparent else Colors.white,
      ];
      const stops = <double>[0.0, 0.10, 0.90, 1.0];
      content = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: AlignmentDirectional.centerStart,
          end: AlignmentDirectional.centerEnd,
          colors: colors,
          stops: stops,
        ).createShader(bounds, textDirection: textDirection),
        child: content,
      );
    }

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        _updateFromMetrics(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _updateFromMetrics(notification.metrics);
          return false;
        },
        child: content,
      ),
    );
  }
}

import 'package:flutter/material.dart';

/// Spacing scale for the parent app. All screen padding and gaps come from
/// here so two screens never disagree about what "a small gap" is.
abstract final class AppSpace {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

/// Corner radii. `xs` for chart bars and other hairline shapes, `sm` for
/// inline pills, `md` for cards/dialogs and `lg` for large sheets.
abstract final class AppRadius {
  static const double xs = 2;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
}

/// Elevation roles. Cards sit almost flat; dialogs lift off the surface.
abstract final class AppElevation {
  static const double flat = 0;
  static const double card = 1;
  static const double dialog = 6;
}

/// The one text-style definition. [AppTheme] publishes this as
/// `ThemeData.textTheme`, so a screen uses `Theme.of(context).textTheme.*`
/// and every screen gets the same sizes, heights and weights. Styles carry no
/// colour: Material applies the light/dark `onSurface` colour.
abstract final class AppType {
  static const TextTheme textTheme = TextTheme(
    headlineMedium: TextStyle(fontSize: 28, height: 36 / 28, fontWeight: FontWeight.w400),
    titleLarge: TextStyle(fontSize: 22, height: 28 / 22, fontWeight: FontWeight.w400),
    titleMedium: TextStyle(fontSize: 16, height: 24 / 16, fontWeight: FontWeight.w500),
    titleSmall: TextStyle(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w500),
    bodyLarge: TextStyle(fontSize: 16, height: 24 / 16, fontWeight: FontWeight.w400),
    bodyMedium: TextStyle(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w400),
    bodySmall: TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w400),
    labelLarge: TextStyle(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w500),
    labelMedium: TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w500),
    labelSmall: TextStyle(fontSize: 11, height: 16 / 11, fontWeight: FontWeight.w500),
  );

  /// Monospaced-feeling pairing code (six digits, wide tracking).
  static const TextStyle pairingCode = TextStyle(
    fontSize: 56,
    height: 1.1,
    fontWeight: FontWeight.bold,
    letterSpacing: 12,
  );

  /// Tick labels on the fl_chart bar chart: smaller than [labelSmall] because
  /// every app name on the x-axis competes for a 320 px width.
  static const TextStyle chartTick = TextStyle(fontSize: 10, height: 1.2, fontWeight: FontWeight.w400);

  /// One one-time recovery code (`XXXX-XXXX-XXXX-XXXX`). A fixed-width face
  /// keeps the hyphen groups aligned when the parent reads them back.
  static const TextStyle recoveryCode = TextStyle(
    fontSize: 16,
    height: 24 / 16,
    fontWeight: FontWeight.w500,
    fontFamily: 'monospace',
    letterSpacing: 0.4,
  );
}

/// Semantic colour roles for one brightness. A screen asks for a role
/// (`danger`, `surfaceVariant`, …) rather than naming a Material colour.
///
/// `danger`, `warn` and `ok` are the body-text/status roles: each keeps at
/// least 4.5:1 contrast against both [surface] and [surfaceVariant] (checked
/// by `test/design_system_test.dart`). `severityCritical`, `severityWarning`
/// and `severityInfo` are the legacy alert-dot roles. Their light values are
/// the ones the existing alert widget test pins (`Colors.red`, `Colors.amber`,
/// `Colors.blue`); dark mode re-maps them to lighter variants so the dots stay
/// visible on a dark card. Those dot roles are graphics, not text: `amber` on
/// white is 1.63:1 by design (the pin), so severity *labels* use the separate
/// `severityCriticalText` / `severityWarningText` / `severityInfoText` roles,
/// which are ≥ 4.5:1 on both surfaces and on their own 15% tint.
@immutable
class AppTokens extends ThemeExtension<AppTokens> {
  final Color surface;
  final Color surfaceVariant;
  final Color surfaceContainer;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color border;
  final Color danger;
  final Color warn;
  final Color ok;
  final Color onDanger;
  final Color onOk;

  /// Background tints for the Urgent and Check soon / waiting levels (brand
  /// #FBE9ED and #FFF0D2 in light). The level word on top keeps >= 4.5:1.
  final Color urgentTint;
  final Color waitingTint;
  final Color severityCritical;
  final Color severityWarning;
  final Color severityInfo;

  /// Text-safe severity foregrounds for labels and chips. The dot roles above
  /// stay pinned to the Material values; these are the accessible pair.
  final Color severityCriticalText;
  final Color severityWarningText;
  final Color severityInfoText;

  /// Wellbeing ring thresholds (low < 50, mid < 75, high otherwise). The
  /// light values are the Material colours the existing ring test pins.
  final Color wellbeingLow;
  final Color wellbeingMid;
  final Color wellbeingHigh;

  /// Usage category palette mirrored from `docs/design/tokens.json` (`usageCategory`).
  /// Red stays reserved for over-limit / danger roles; social uses purple.
  final Color usageCategoryVideo;
  final Color usageCategoryGames;
  final Color usageCategorySocial;
  final Color usageCategoryLearning;
  final Color usageCategoryBrowsing;
  final Color usageCategoryCommunication;
  final Color usageCategoryOther;

  final double elevationCard;
  final double elevationDialog;

  const AppTokens({
    required this.surface,
    required this.surfaceVariant,
    required this.surfaceContainer,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.border,
    required this.danger,
    required this.warn,
    required this.ok,
    required this.onDanger,
    required this.onOk,
    required this.urgentTint,
    required this.waitingTint,
    required this.severityCritical,
    required this.severityWarning,
    required this.severityInfo,
    required this.severityCriticalText,
    required this.severityWarningText,
    required this.severityInfoText,
    required this.wellbeingLow,
    required this.wellbeingMid,
    required this.wellbeingHigh,
    this.usageCategoryVideo = const Color(0xFF096A62),
    this.usageCategoryGames = const Color(0xFFC96A12),
    this.usageCategorySocial = const Color(0xFF7A3E8E),
    this.usageCategoryLearning = const Color(0xFF1F4E9A),
    this.usageCategoryBrowsing = const Color(0xFF3D5A2A),
    this.usageCategoryCommunication = const Color(0xFF8A4B00),
    this.usageCategoryOther = const Color(0xFF6B7775),
    this.elevationCard = AppElevation.card,
    this.elevationDialog = AppElevation.dialog,
  });

  // Light values follow the brand in the approved UX final (OSRA-UX-Final-Decisions, p. ii,
  // 25 Nov 2026): Primary #096A62, Ink #153B36, Surface #F4F8F6 with white cards,
  // Check soon / waiting #FFF0D2, Urgent #FBE9ED. Karim, 28 Nov 2026: every screen uses them.
  static const AppTokens light = AppTokens(
    surface: Color(0xFFF4F8F6),
    surfaceVariant: Color(0xFFFFFFFF),
    surfaceContainer: Color(0xFFFFFFFF),
    primary: Color(0xFF096A62),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFD3EBE6),
    onPrimaryContainer: Color(0xFF053F3A),
    onSurface: Color(0xFF153B36),
    onSurfaceVariant: Color(0xFF4A6360),
    border: Color(0xFFC9D6D3),
    danger: Color(0xFFB3261E),
    warn: Color(0xFF7A5900),
    ok: Color(0xFF1B5E20),
    onDanger: Color(0xFFFFFFFF),
    onOk: Color(0xFFFFFFFF),
    urgentTint: Color(0xFFFBE9ED),
    waitingTint: Color(0xFFFFF0D2),
    severityCritical: Colors.red, // pinned by the alert test (runtime type included)
    severityWarning: Colors.amber, // pinned by the alert test
    severityInfo: Colors.blue, // pinned by the alert test
    severityCriticalText: Color(0xFFB3261E),
    severityWarningText: Color(0xFF7A5900),
    severityInfoText: Color(0xFF0B57D0),
    wellbeingLow: Colors.red, // pinned by the wellbeing ring test
    wellbeingMid: Colors.amber, // pinned by the wellbeing ring test
    wellbeingHigh: Colors.green, // pinned by the wellbeing ring test
    usageCategoryVideo: Color(0xFF096A62),
    usageCategoryGames: Color(0xFFC96A12),
    usageCategorySocial: Color(0xFF7A3E8E),
    usageCategoryLearning: Color(0xFF1F4E9A),
    usageCategoryBrowsing: Color(0xFF3D5A2A),
    usageCategoryCommunication: Color(0xFF8A4B00),
    usageCategoryOther: Color(0xFF6B7775),
  );

  // Dark values: the same teal family, lightened for a dark page.
  static const AppTokens dark = AppTokens(
    surface: Color(0xFF0F1514),
    surfaceVariant: Color(0xFF1E2826),
    surfaceContainer: Color(0xFF172020),
    primary: Color(0xFF7FD6CB),
    onPrimary: Color(0xFF003732),
    primaryContainer: Color(0xFF0B4F49),
    onPrimaryContainer: Color(0xFFBDEFE8),
    onSurface: Color(0xFFDDE6E3),
    onSurfaceVariant: Color(0xFFB5C7C3),
    border: Color(0xFF3F4E4B),
    danger: Color(0xFFFFB4AB),
    warn: Color(0xFFFFD37A),
    ok: Color(0xFF7CDB9E),
    onDanger: Color(0xFF690005),
    onOk: Color(0xFF00391B),
    urgentTint: Color(0xFF4A2026),
    waitingTint: Color(0xFF3F3216),
    severityCritical: Color(0xFFFF8A80),
    severityWarning: Color(0xFFFFD54F),
    severityInfo: Color(0xFF82B1FF),
    severityCriticalText: Color(0xFFFFB4AB),
    severityWarningText: Color(0xFFFFD37A),
    severityInfoText: Color(0xFF82B1FF),
    wellbeingLow: Color(0xFFFF8A80),
    wellbeingMid: Color(0xFFFFD54F),
    wellbeingHigh: Color(0xFF7CDB9E),
    usageCategoryVideo: Color(0xFF7DB4FF),
    usageCategoryGames: Color(0xFFFFB454),
    usageCategorySocial: Color(0xFFE6A8D0),
    usageCategoryLearning: Color(0xFFB7D48A),
    usageCategoryBrowsing: Color(0xFF86D4BE),
    usageCategoryCommunication: Color(0xFFFFD9A0),
    usageCategoryOther: Color(0xFF8A9BA3),
  );

  @override
  AppTokens copyWith({
    Color? surface,
    Color? surfaceVariant,
    Color? surfaceContainer,
    Color? primary,
    Color? onPrimary,
    Color? primaryContainer,
    Color? onPrimaryContainer,
    Color? onSurface,
    Color? onSurfaceVariant,
    Color? border,
    Color? danger,
    Color? warn,
    Color? ok,
    Color? onDanger,
    Color? onOk,
    Color? urgentTint,
    Color? waitingTint,
    Color? severityCritical,
    Color? severityWarning,
    Color? severityInfo,
    Color? severityCriticalText,
    Color? severityWarningText,
    Color? severityInfoText,
    Color? wellbeingLow,
    Color? wellbeingMid,
    Color? wellbeingHigh,
    Color? usageCategoryVideo,
    Color? usageCategoryGames,
    Color? usageCategorySocial,
    Color? usageCategoryLearning,
    Color? usageCategoryBrowsing,
    Color? usageCategoryCommunication,
    Color? usageCategoryOther,
    double? elevationCard,
    double? elevationDialog,
  }) {
    return AppTokens(
      surface: surface ?? this.surface,
      surfaceVariant: surfaceVariant ?? this.surfaceVariant,
      surfaceContainer: surfaceContainer ?? this.surfaceContainer,
      primary: primary ?? this.primary,
      onPrimary: onPrimary ?? this.onPrimary,
      primaryContainer: primaryContainer ?? this.primaryContainer,
      onPrimaryContainer: onPrimaryContainer ?? this.onPrimaryContainer,
      onSurface: onSurface ?? this.onSurface,
      onSurfaceVariant: onSurfaceVariant ?? this.onSurfaceVariant,
      border: border ?? this.border,
      danger: danger ?? this.danger,
      warn: warn ?? this.warn,
      ok: ok ?? this.ok,
      onDanger: onDanger ?? this.onDanger,
      onOk: onOk ?? this.onOk,
      urgentTint: urgentTint ?? this.urgentTint,
      waitingTint: waitingTint ?? this.waitingTint,
      severityCritical: severityCritical ?? this.severityCritical,
      severityWarning: severityWarning ?? this.severityWarning,
      severityInfo: severityInfo ?? this.severityInfo,
      severityCriticalText: severityCriticalText ?? this.severityCriticalText,
      severityWarningText: severityWarningText ?? this.severityWarningText,
      severityInfoText: severityInfoText ?? this.severityInfoText,
      wellbeingLow: wellbeingLow ?? this.wellbeingLow,
      wellbeingMid: wellbeingMid ?? this.wellbeingMid,
      wellbeingHigh: wellbeingHigh ?? this.wellbeingHigh,
      usageCategoryVideo: usageCategoryVideo ?? this.usageCategoryVideo,
      usageCategoryGames: usageCategoryGames ?? this.usageCategoryGames,
      usageCategorySocial: usageCategorySocial ?? this.usageCategorySocial,
      usageCategoryLearning: usageCategoryLearning ?? this.usageCategoryLearning,
      usageCategoryBrowsing: usageCategoryBrowsing ?? this.usageCategoryBrowsing,
      usageCategoryCommunication:
          usageCategoryCommunication ?? this.usageCategoryCommunication,
      usageCategoryOther: usageCategoryOther ?? this.usageCategoryOther,
      elevationCard: elevationCard ?? this.elevationCard,
      elevationDialog: elevationDialog ?? this.elevationDialog,
    );
  }

  @override
  AppTokens lerp(ThemeExtension<AppTokens>? other, double t) {
    if (other is! AppTokens) return this;
    Color fade(Color a, Color b) => Color.lerp(a, b, t)!;
    double mix(double a, double b) => a + (b - a) * t;
    return AppTokens(
      surface: fade(surface, other.surface),
      surfaceVariant: fade(surfaceVariant, other.surfaceVariant),
      surfaceContainer: fade(surfaceContainer, other.surfaceContainer),
      primary: fade(primary, other.primary),
      onPrimary: fade(onPrimary, other.onPrimary),
      primaryContainer: fade(primaryContainer, other.primaryContainer),
      onPrimaryContainer: fade(onPrimaryContainer, other.onPrimaryContainer),
      onSurface: fade(onSurface, other.onSurface),
      onSurfaceVariant: fade(onSurfaceVariant, other.onSurfaceVariant),
      border: fade(border, other.border),
      danger: fade(danger, other.danger),
      warn: fade(warn, other.warn),
      ok: fade(ok, other.ok),
      onDanger: fade(onDanger, other.onDanger),
      onOk: fade(onOk, other.onOk),
      urgentTint: fade(urgentTint, other.urgentTint),
      waitingTint: fade(waitingTint, other.waitingTint),
      severityCritical: fade(severityCritical, other.severityCritical),
      severityWarning: fade(severityWarning, other.severityWarning),
      severityInfo: fade(severityInfo, other.severityInfo),
      severityCriticalText: fade(severityCriticalText, other.severityCriticalText),
      severityWarningText: fade(severityWarningText, other.severityWarningText),
      severityInfoText: fade(severityInfoText, other.severityInfoText),
      wellbeingLow: fade(wellbeingLow, other.wellbeingLow),
      wellbeingMid: fade(wellbeingMid, other.wellbeingMid),
      wellbeingHigh: fade(wellbeingHigh, other.wellbeingHigh),
      usageCategoryVideo: fade(usageCategoryVideo, other.usageCategoryVideo),
      usageCategoryGames: fade(usageCategoryGames, other.usageCategoryGames),
      usageCategorySocial: fade(usageCategorySocial, other.usageCategorySocial),
      usageCategoryLearning: fade(usageCategoryLearning, other.usageCategoryLearning),
      usageCategoryBrowsing: fade(usageCategoryBrowsing, other.usageCategoryBrowsing),
      usageCategoryCommunication:
          fade(usageCategoryCommunication, other.usageCategoryCommunication),
      usageCategoryOther: fade(usageCategoryOther, other.usageCategoryOther),
      elevationCard: mix(elevationCard, other.elevationCard),
      elevationDialog: mix(elevationDialog, other.elevationDialog),
    );
  }
}

/// `context.tokens` is the screen-facing entry point. Falling back to
/// [AppTokens.light] keeps standalone widget tests (which pump a bare
/// `MaterialApp`) rendering the same roles without wiring the whole theme.
extension AppTokensContext on BuildContext {
  AppTokens get tokens => Theme.of(this).extension<AppTokens>() ?? AppTokens.light;
}

/// One lookup for the severity rule shared by the alerts feed, the concerns
/// vault, the search-safety list and the decryption modal. [severityDot] is
/// the icon/dot palette that the alert test pins; [severityText] is its
/// readable pair for labels.
extension AppSeverityTokens on AppTokens {
  Color severityDot(String severity) => switch (severity.toLowerCase()) {
        'critical' => severityCritical,
        'warning' => severityWarning,
        _ => severityInfo,
      };

  Color severityText(String severity) => switch (severity.toLowerCase()) {
        'critical' => severityCriticalText,
        'warning' => severityWarningText,
        _ => severityInfoText,
      };

  /// Category colour lookup mirrored from `docs/design/tokens.json` (`usageCategory`).
  Color usageCategoryColor(String category) => switch (category) {
        'video' => usageCategoryVideo,
        'games' => usageCategoryGames,
        'social' => usageCategorySocial,
        'learning' => usageCategoryLearning,
        'browsing' => usageCategoryBrowsing,
        'communication' => usageCategoryCommunication,
        _ => usageCategoryOther,
      };
}

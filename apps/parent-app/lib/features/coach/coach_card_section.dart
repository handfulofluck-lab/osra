import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/locale_provider.dart';
import 'coach_content.dart';
import 'local_help_numbers.dart';

/// Feature #16 & #1148: expandable "How to talk about this" coaching section.
/// Reused by the alert-detail dialog and the social-concerns vault; the card
/// follows the active app locale across all 7 shipped languages and keeps a
/// manual inline language switch.
class CoachCardSection extends StatefulWidget {
  final CoachCard card;

  /// The family's region (`US`, `EU`, `UK`, `OTHER`), used only as the fallback
  /// for the emergency number when the device locale carries no country. The
  /// card always resolves from the device first (#723).
  final String? region;
  final bool compact;

  const CoachCardSection({
    super.key,
    required this.card,
    this.region,
    this.compact = false,
  });

  @override
  State<CoachCardSection> createState() => _CoachCardSectionState();
}

class _CoachCardSectionState extends State<CoachCardSection> {
  String? _localeCodeOverride;

  String _activeCode(BuildContext context) {
    final appCode = Localizations.localeOf(context).languageCode;
    final code = _localeCodeOverride ?? appCode;
    return kSupportedLanguageCodes.contains(code) ? code : 'en';
  }

  String _alternateCode(BuildContext context) {
    final appCode = Localizations.localeOf(context).languageCode;
    final current = _activeCode(context);
    if (appCode == 'en') {
      return current == 'ar' ? 'en' : 'ar';
    }
    return current == 'en' ? appCode : 'en';
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final activeCode = _activeCode(context);
    final alternateCode = _alternateCode(context);
    final cardL10n = lookupAppLocalizations(Locale(activeCode));
    final cardDirection =
        isRtlLanguageCode(activeCode) ? TextDirection.rtl : TextDirection.ltr;

    final numbers = resolveHelpNumbers(
        countryCode: deviceCountryCode(), region: widget.region);
    final title = card.titleFor(cardL10n);
    final body = fillHelpNumbersFor(card.bodyFor(cardL10n), numbers, cardL10n);
    final tips = <String>[
      for (final tip in card.tipsFor(cardL10n))
        fillHelpNumbersFor(tip, numbers, cardL10n),
    ];
    final hideLeading = widget.compact ||
        MediaQuery.textScalerOf(context).scale(1) >= 1.5 ||
        MediaQuery.sizeOf(context).width < 360;
    return Directionality(
      textDirection: cardDirection,
      child: ExpansionTile(
        tilePadding: hideLeading ? EdgeInsets.zero : null,
        leading: hideLeading ? null : const Icon(Icons.forum_outlined),
        title: Text(cardL10n.coachSectionHeading),
        subtitle: Text(title),
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(body),
                  const SizedBox(height: 8),
                  for (final tip in tips)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsetsDirectional.only(end: 6),
                            child: Text('•'),
                          ),
                          Expanded(child: Text(tip)),
                        ],
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      key: const ValueKey('coachLangToggle'),
                      onPressed: () =>
                          setState(() => _localeCodeOverride = alternateCode),
                      icon: const Icon(Icons.translate, size: 18),
                      label: Text(coachToggleLabel(alternateCode)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

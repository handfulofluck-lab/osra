import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../coach/local_help_numbers.dart';

/// #1375 (final legal pack, Schedule 6.1 and 6.2): what every message alert says about its own limits, and what
/// an urgent one says first.

/// Concerns that can mean immediate danger. When the server shortens an alert's list, one of these stays in it
/// (`keepMostSerious` in `concernTypes.ts`); a test on each side names the four.
const _urgentConcerns = {'self_harm', 'grooming', 'grooming_risk', 'violence'};

/// True when the alert may be about immediate danger: one of the concerns above, or `critical` severity.
bool isUrgentAlert(String severity, String category, List<String> concernTypes) =>
    severity.trim().toLowerCase() == 'critical' ||
    [category, ...concernTypes].any((c) => _urgentConcerns.contains(c.trim().toLowerCase()));

/// The concerns of the message that [alert] names as its latest, and of no other. An alert that groups many messages
/// carries at most five concerns, and one stored before the server put urgent ones first can lack the latest one.
List<String> latestMessageConcerns(Alert alert, Iterable<SocialConcernEvent>? events) {
  final id = alert.metadata['latestSourceEventId'];
  if (id is! String || id.trim().isEmpty || events == null) return const [];
  return events.where((event) => event.id == id.trim()).firstOrNull?.concernTypes ?? const [];
}

/// The emergency line, always visible. The coaching card carries the same sentence, but it starts folded, and
/// the pack asks for a clear instruction that does not wait for anything.
class UrgentHelpNote extends StatelessWidget {
  const UrgentHelpNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final numbers = resolveHelpNumbers(countryCode: deviceCountryCode());
    return Container(
      key: const ValueKey('alertUrgentHelp'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: tokens.surfaceVariant,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.danger),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.emergency_outlined, color: tokens.danger, size: 24),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              l10n.coachSelfHarmTip4(numbers.emergencyClauseFor(l10n)),
              style: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.copyWith(color: tokens.onSurface, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// The accuracy limit, always, and the excerpt limit when there is an excerpt to read ([hasExcerpt]). The correction route is the "Concerning / Not concerning" vote below it.
class AlertLimitsNote extends StatelessWidget {
  final bool hasExcerpt;
  const AlertLimitsNote({super.key, required this.hasExcerpt});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = Theme.of(context)
        .textTheme
        .bodyMedium
        ?.copyWith(color: context.tokens.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.p15CanBeWrong, key: const ValueKey('p15CanBeWrong'), style: style),
        if (hasExcerpt) ...[
          const SizedBox(height: AppSpace.xs),
          Text(l10n.alertExcerptLimit, key: const ValueKey('alertExcerptLimit'), style: style),
        ],
      ],
    );
  }
}

import '../../api/models.dart';
import '../../l10n/app_localizations.dart';

/// #1735 (Parent part of #1708): who wrote the flagged line decides the header, the coaching card and
/// the "help block" action. The API sends `flaggedDirection` as `inbound` (the child received it),
/// `outbound` (the child wrote it) or nothing (not known). Not known is never read as inbound.
const String kDirectionInbound = 'inbound';
const String kDirectionOutbound = 'outbound';

/// `inbound`, `outbound`, or `null` for anything else (missing, `unknown`, a value this build does not know).
String? normalizeFlaggedDirection(Object? raw) {
  if (raw is! String) return null;
  final value = raw.trim().toLowerCase();
  return (value == kDirectionInbound || value == kDirectionOutbound) ? value : null;
}

/// The direction an alert's screens use: the flagged message's own, when its event is loaded; otherwise
/// what the alert carries, if anything. A grouped alert follows the message it opens on (the newest).
String? alertFlaggedDirection(Alert alert, [SocialConcernEvent? event]) =>
    normalizeFlaggedDirection(event?.flaggedDirection) ??
    normalizeFlaggedDirection(alert.metadata['flaggedDirection']);

/// The line under an alert's title: "From {contact}" only when the child received the flagged line,
/// "Sent to {contact}" when the child wrote it, and "Chat with {contact}" when that is not known.
String socialContactHeaderLine(AppLocalizations l10n, String? flaggedDirection, String contactDisplay) =>
    switch (normalizeFlaggedDirection(flaggedDirection)) {
      kDirectionInbound => l10n.socialAlertFromContactOnly(contactDisplay),
      kDirectionOutbound => l10n.socialAlertSentToContact(contactDisplay),
      _ => l10n.socialAlertChatWithContact(contactDisplay),
    };

/// "Help {child} block {contact}" is advice for a child who received something. It shows when the
/// flagged line is inbound, and always for grooming, where blocking the contact is right whoever
/// wrote the line that was flagged.
bool showsHelpBlockAction({
  required String? flaggedDirection,
  required String category,
  List<String> concernTypes = const [],
}) {
  if (normalizeFlaggedDirection(flaggedDirection) == kDirectionInbound) return true;
  bool grooming(String v) {
    final t = v.trim().toLowerCase();
    return t == 'grooming' || t == 'grooming_risk';
  }

  return grooming(category) || concernTypes.any(grooming);
}

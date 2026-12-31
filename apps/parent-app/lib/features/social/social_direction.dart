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

/// The direction an alert's screens use.
///
/// With the alert's flagged messages loaded ([groupEvents]), it is the direction they all share; when
/// they do not all agree (one inbound and one outbound, or any of them not known) it is not known, so
/// a mixed group gets the neutral header and card. With only one message loaded ([event]) it is that
/// message's. With nothing loaded it is what the alert itself carries, if anything.
String? alertFlaggedDirection(Alert alert,
    [SocialConcernEvent? event, Iterable<SocialConcernEvent> groupEvents = const []]) {
  final group = [...groupEvents];
  if (event != null && !group.any((e) => e.id == event.id)) group.add(event);
  if (group.isEmpty) return normalizeFlaggedDirection(alert.metadata['flaggedDirection']);
  final directions = group.map((e) => normalizeFlaggedDirection(e.flaggedDirection)).toSet();
  return directions.length == 1 ? directions.single : null;
}

/// #1575: whether the phone reported the raw sender address as a service/operator.
///
/// Follows the same unanimous-group rule as [alertFlaggedDirection]: when grouped events disagree
/// (or any omits the field), returns `null` so the app fails safe and never hides block/advice on
/// an uncertain or mixed group.
bool? alertSenderIsService(Alert alert,
    [SocialConcernEvent? event, Iterable<SocialConcernEvent> groupEvents = const []]) {
  final group = [...groupEvents];
  if (event != null && !group.any((e) => e.id == event.id)) group.add(event);
  if (group.isEmpty) return alert.senderIsService;
  final flags = group.map((e) => e.senderIsService).toSet();
  return flags.length == 1 ? flags.single : null;
}

/// The line under an alert's title: "From {contact}" only when the child received the flagged line,
/// "Sent to {contact}" when the child wrote it, and "Chat with {contact}" when that is not known.
String socialContactHeaderLine(AppLocalizations l10n, String? flaggedDirection, String contactDisplay) =>
    switch (normalizeFlaggedDirection(flaggedDirection)) {
      kDirectionInbound => l10n.socialAlertFromContactOnly(contactDisplay),
      kDirectionOutbound => l10n.socialAlertSentToContact(contactDisplay),
      _ => l10n.socialAlertChatWithContact(contactDisplay),
    };

/// "Help {child} block {contact}" is advice for a child who received something.
///
/// - #1575: hidden whenever the phone reported the raw sender address as a service/operator
///   (`senderIsService == true`), including self-harm, grooming and sexual content (where the
///   alert and coaching advice stay, and only the block button goes). When `senderIsService` is
///   `false` or `null` (private number, older app, or chat app), falls through unchanged.
/// - #1735: otherwise hidden only when the flagged line is known to be the child's own (outbound)
///   and the alert is not grooming, where blocking the contact is right whoever wrote the line.
///   Not known, a mixed group included, keeps the action.
bool showsHelpBlockAction({
  required String? flaggedDirection,
  required String category,
  List<String> concernTypes = const [],
  bool? senderIsService,
}) {
  if (senderIsService == true) return false;
  if (normalizeFlaggedDirection(flaggedDirection) != kDirectionOutbound) return true;
  bool grooming(String v) {
    final t = v.trim().toLowerCase();
    return t == 'grooming' || t == 'grooming_risk';
  }

  return grooming(category) || concernTypes.any(grooming);
}

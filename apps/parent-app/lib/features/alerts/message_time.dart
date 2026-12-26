import '../../api/models.dart';
import '../../l10n/app_localizations.dart';
import 'alert_detail_screen.dart' show formatAlertLocalTime;
import 'alerts_screen.dart' show formatAlertDetailTime;

/// How much older than the alert's last activity a message has to be before the lists say so. In the opened alert: how far
/// the times of writing and reading have to be apart before it shows both.
const kLateMessageAfter = Duration(minutes: 10);

/// The sentence for [time] around a ready text such as "yesterday at 15:52".
String messageTimeWords(MessageTime time, String when, AppLocalizations l10n) =>
    time.searched
        ? l10n.alertSearchMade(when)
        : time.written
            ? l10n.alertMessageWritten(when)
            : l10n.alertMessageRead(when);

/// "Written yesterday at 15:52", or "Read by OSRA …" when the phone only knows when it read the message. A search says
/// "Searched …".
String formatMessageTime(
  MessageTime time, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final when =
      formatAlertDetailTime(time.at, l10n: l10n, localeName: localeName, now: now);
  return messageTimeWords(time, when, l10n);
}

/// The second line for a message that was read long after it was written, otherwise null. Without it nobody could tell an
/// old message from a wrong clock on the phone.
String? messageReadLine(
  SocialConcernEvent? event, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final written = event?.messageTime;
  final readAt = event?.readAt;
  if (written == null ||
      !written.written ||
      readAt == null ||
      readAt.difference(written.at).abs() <= kLateMessageAfter) {
    return null;
  }
  return formatMessageTime(MessageTime(readAt, written: false),
      l10n: l10n, localeName: localeName, now: now);
}

/// The time of one message in an opened alert, on two lines when [messageReadLine] has something to say. An event without
/// a time of its own says when OSRA recorded it. Needs [event.createdAt].
String formatEventTime(
  SocialConcernEvent event, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final time = event.messageTime;
  if (time == null) {
    return formatAlertLocalTime(event.createdAt!,
        l10n: l10n, localeName: localeName, now: now);
  }
  return [
    formatMessageTime(time, l10n: l10n, localeName: localeName, now: now),
    messageReadLine(event, l10n: l10n, localeName: localeName, now: now),
  ].nonNulls.join('\n');
}

/// For a list: the time of the message when it reached the parent late, otherwise null. The row keeps its place, because
/// the alert is new to the parent.
String? lateMessageLine(
  Alert alert, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final message = alert.newestMessage;
  final activity = alert.effectiveTimestamp;
  if (message == null ||
      activity == null ||
      activity.difference(message.at) <= kLateMessageAfter) {
    return null;
  }
  return formatMessageTime(message,
      l10n: l10n, localeName: localeName, now: now);
}

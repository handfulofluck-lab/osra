import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/message_time.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

/// #1430, ADR-0096: the parent sees when a message was written, or when the phone read it.
void main() {
  setUpAll(initializeDateFormatting);
  final en = lookupAppLocalizations(const Locale('en'));
  final now = DateTime(2026, 12, 26, 12, 0);
  String iso(DateTime at) => at.toUtc().toIso8601String();

  Alert alert({DateTime? message, String kind = 'written', DateTime? activity}) => Alert(
        id: 'a',
        childId: 'c',
        severity: 'warning',
        category: 'social_concern',
        title: 'Social concern in WhatsApp',
        body: '1 concerning message on WhatsApp',
        createdAt: activity ?? now,
        lastActivityAt: activity ?? now,
        metadata: {
          'app': 'whatsapp',
          if (message != null) 'newestMessage': {'at': iso(message), 'kind': kind},
        },
      );
  String? row(Alert a) => lateMessageLine(a, l10n: en, localeName: 'en', now: now);
  final yesterday = DateTime(2026, 12, 25, 15, 52);

  test('a message knows its own time first, then the time it was read', () {
    SocialConcernEvent event(Map<String, dynamic> times) => SocialConcernEvent.fromJson({
          'id': 'e', 'childId': 'c', 'app': 'whatsapp', 'preview': 'x', 'createdAt': iso(now), ...times,
        });
    String line(Map<String, dynamic> times) =>
        formatEventTime(event(times), l10n: en, localeName: 'en', now: now);
    final read = {'capturedAt': iso(DateTime(2026, 12, 25, 16, 0))};
    expect(line({...read, 'writtenAt': iso(yesterday)}), 'Written yesterday at \u206615:52\u2069');
    // Read a day later: both, because it can be an old message or a wrong clock on the phone.
    expect(line({'writtenAt': iso(yesterday), 'capturedAt': iso(now)}),
        'Written yesterday at \u206615:52\u2069\nRead by OSRA at \u206612:00\u2069');
    expect(line(read), 'Read by OSRA yesterday at \u206616:00\u2069');
    expect(line({}), 'Recorded by OSRA at \u206612:00\u2069');
    expect(line({'writtenAt': 'soon', 'capturedAt': 5}), startsWith('Recorded'));
  });

  test('a list names the time of a message that came late', () {
    expect(row(alert(message: yesterday)), 'Written yesterday at \u206615:52\u2069');
    expect(row(alert(message: yesterday, kind: 'read')), startsWith('Read by OSRA yesterday'));
    // Mutant: every row gets the long line.
    expect(row(alert(message: now.subtract(const Duration(minutes: 10)))), isNull);
    expect(row(alert(message: now.subtract(const Duration(minutes: 11)))), isNotNull);
    expect(row(alert()), isNull);
    expect(row(alert(message: yesterday, kind: 'sent')), isNull);
  });

  test('a notification says when the message was written, also when the alert itself is new', () {
    String? line(Alert a, {DateTime? raised}) => lateAlertLine(
        NotificationDelivery(alert: a, createdAt: raised ?? now), l10n: en, now: now);
    // Mutant: only the age of the alert counts.
    expect(line(alert(message: yesterday)), 'Written yesterday at \u206615:52\u2069');
    expect(line(alert(message: yesterday, kind: 'read')), startsWith('Read by OSRA'));
    expect(line(alert(message: now)), isNull);
    // The newest message came after this notification, so its time says nothing about it.
    expect(line(alert(message: now), raised: yesterday), startsWith('Recorded by OSRA yesterday'));
  });

  test('a search says when it was made', () {
    final searchAlert = Alert(
      id: 'a', childId: 'c', severity: 'warning', category: 'self_harm', title: 't', body: 'b',
      createdAt: now, lastActivityAt: now,
      metadata: {
        'bodyKey': 'alertBodySearchFlagged',
        'newestMessage': {'at': iso(yesterday), 'kind': 'read'},
      },
    );
    expect(row(searchAlert), 'Searched yesterday at \u206615:52\u2069');
    expect(lateAlertLine(NotificationDelivery(alert: searchAlert, createdAt: now), l10n: en, now: now),
        'Searched yesterday at \u206615:52\u2069');
    SocialConcernEvent event(String app) => SocialConcernEvent.fromJson(
        {'id': 'e', 'app': app, 'preview': 'x', 'createdAt': iso(now), 'capturedAt': iso(yesterday)});
    expect(event('search:google').messageTime?.searched, isTrue);
    expect(event('whatsapp').messageTime?.searched, isFalse);
  });

  test('a search carries the time it was made and the time the server got it', () {
    SearchEventItem item(Object? captured) => SearchEventItem.fromJson(
        {'id': 's', 'engine': 'google', 'query': 'q', 'createdAt': iso(now), 'capturedAt': captured});
    expect(item(iso(yesterday)).createdAt!.toLocal(), now);
    expect(item(iso(yesterday)).shownAt!.toLocal(), yesterday);
    final again = SearchEventItem.fromJson(item(iso(yesterday)).toJson());
    expect((again.searchedAt?.at.toLocal(), again.createdAt?.toLocal()), (yesterday, now));
    for (final none in [null, 'soon', 5]) {
      expect(item(none).shownAt!.toLocal(), now);
      expect(item(none).searchedAt, isNull);
    }
  });

  test('the sentences exist in every language', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      final lines = {l10n.alertMessageWritten('X'), l10n.alertMessageRead('X'), l10n.alertSearchMade('X'), l10n.alertDetailRecorded('X')};
      expect(lines, hasLength(4), reason: '$locale');
      for (final line in lines) {
        expect(line, contains('X'));
      }
    }
  });
}

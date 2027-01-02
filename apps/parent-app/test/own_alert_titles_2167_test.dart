import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/computer_zone_question.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #2167: six alerts were titled "Protection tampered with" although nobody had tampered with anything. Each has its
/// own title and sentence, in the parent's language, also when the phone or computer sent English only.
void main() {
  const languages = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];
  final en = lookupAppLocalizations(const Locale('en'));

  Alert alertOf(String type, [Map<String, dynamic> metadata = const {}]) => Alert(
        id: 'a-$type',
        childId: 'child-1',
        severity: 'warning',
        category: 'tamper',
        title: 'SENDER ENGLISH TITLE',
        body: 'SENDER ENGLISH BODY',
        acknowledged: false,
        createdAt: DateTime.utc(2026, 12, 24, 1),
        metadata: {'type': type, ...metadata},
      );

  final missing = alertOf('permission_missing', {
    'missing': ['notification_listener', 'device_admin'],
    'bodyKey': 'alertBodyPermissionMissing',
    'bodyParams': {'childName': 'Child One', 'steps': 'notification listener, device admin'},
  });

  final words = <Alert, (String Function(AppLocalizations), String Function(AppLocalizations))>{
    missing: (
      (l) => l.alertTitlePermissionMissing,
      (l) => l.alertBodyPermissionMissing(
            firstStrongIsolate('Child One'),
            '${l.grantNotificationListener}${l.listSeparator}${l.grantDeviceAdmin}',
          ),
    ),
    alertOf('device_replaced', {
      'bodyKey': 'alertBodyDeviceReplaced',
      'bodyParams': {'newModel': 'Pixel 9'},
    }): (
      (l) => l.alertTitleDeviceReplaced,
      (l) => l.alertBodyDeviceReplaced(ltrIsolate('Pixel 9')),
    ),
    // No bodyKey: the way a phone or a computer sends them.
    alertOf('miui_launch_blocked'): ((l) => l.alertTitlePhoneBlockedScreen, (l) => l.alertBodyPhoneBlockedScreen),
    alertOf('tray_pipe_create_failed'): (
      (l) => l.alertTitleComputerPartNotStarted,
      (l) => l.alertBodyComputerPartNotStarted,
    ),
    alertOf('tray_offline_fallback'): ((l) => l.alertTitleComputerLocked, (l) => l.alertBodyComputerLocked),
    alertOf('restriction_store_write_failed'): (
      (l) => l.alertTitleRestrictionNotSaved,
      (l) => l.alertBodyRestrictionNotSaved,
    ),
    alertOf('computer_zone_changed', {
      'bodyKey': 'alertBodyComputerZone',
      'bodyParams': {'newZone': 'Asia/Tokyo', 'oldZone': 'Asia/Dubai'},
    }): (
      (l) => l.alertTitleComputerZone,
      (l) => l.alertBodyComputerZone(
            computerZoneName('Asia/Tokyo', l.localeName),
            computerZoneName('Asia/Dubai', l.localeName),
          ),
    ),
    alertOf('update_not_confirmed', {
      'bodyKey': 'alertBodyUpdateNotConfirmed',
      'bodyParams': {'computer': 'Maya’s laptop'},
    }): (
      (l) => l.alertTitleUpdateNotConfirmed(firstStrongIsolate('Maya’s laptop')),
      (l) => l.alertBodyUpdateNotConfirmed(firstStrongIsolate('Maya’s laptop')),
    ),
    alertOf('parent_pin_count_reset'): ((l) => l.alertTitlePinPaused, (l) => l.alertBodyPinPaused),
  };

  // Mutant: take one type out of alertTitleFor, or one case out of formatGeneralAlertBody.
  for (final MapEntry(key: alert, value: (title, body)) in words.entries) {
    test('${alert.metadata['type']} has its own title and sentence in all 7 languages', () {
      final titles = <String>{}, bodies = <String>{};
      for (final code in languages) {
        final l10n = lookupAppLocalizations(Locale(code));
        final visible = VisibleAlert.from(alert, l10n: l10n, isEnglish: code == 'en');
        expect(visible.title, title(l10n), reason: '$code: the phone notification has the title too');
        expect(visible.title, isNot(l10n.alertTitleTamper), reason: code);
        final shown = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
        expect(shown, body(l10n), reason: code);
        expect(shown, isNot(contains('SENDER ENGLISH')), reason: code);
        titles.add(visible.title);
        bodies.add(shown);
      }
      expect(titles, hasLength(7), reason: 'every title is translated');
      expect(bodies, hasLength(7), reason: 'every sentence is translated');
    });
  }

  // Mutant: show the sentence without a name, or the English one on another screen.
  test('an unconfirmed update without the name of the computer has a title of its own and no half sentence', () {
    final alert = alertOf('update_not_confirmed', {'bodyKey': 'alertBodyUpdateNotConfirmed'});
    for (final code in languages) {
      final l10n = lookupAppLocalizations(Locale(code));
      expect(VisibleAlert.from(alert, l10n: l10n, isEnglish: code == 'en').title, l10n.alertTitleUpdateNotConfirmedGeneric);
      expect(formatGeneralAlertBody(alert, l10n: l10n, localeName: code), code == 'en' ? 'SENDER ENGLISH BODY' : '', reason: code);
    }
  });

  test('after setup nothing speaks of setup or of 30 minutes', () {
    for (final code in languages) {
      final l10n = lookupAppLocalizations(Locale(code));
      final shown = formatGeneralAlertBody(missing, l10n: l10n, localeName: code);
      expect(shown, isNot(contains('30')), reason: code);
      expect(l10n.alertTitlePermissionMissing, isNot(l10n.alertTitleSetupIncomplete), reason: code);
    }
    expect(
      formatGeneralAlertBody(missing, l10n: en, localeName: 'en'),
      "OSRA needs this on ${firstStrongIsolate('Child One')}'s phone: Notification access, Device admin. "
      'Open OSRA Kids on that phone to allow it.',
    );
  });

  test('a permission list that cannot be read shows no half sentence', () {
    for (final list in [null, <String>[], ['', 'overlay'], [42]]) {
      final broken = alertOf('permission_missing', {
        'missing': list,
        'bodyKey': 'alertBodyPermissionMissing',
        'bodyParams': {'childName': 'Child One', 'steps': 'x'},
      });
      expect(formatGeneralAlertBody(broken, l10n: en, localeName: 'en'), 'SENDER ENGLISH BODY');
      expect(
        formatGeneralAlertBody(broken, l10n: lookupAppLocalizations(const Locale('ar')), localeName: 'ar'),
        '',
        reason: 'no English on an Arabic screen',
      );
    }
  });
}

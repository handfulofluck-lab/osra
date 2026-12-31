import 'dart:io';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../tool/screen_report.dart' as report;
import 'screen_catalog.dart';

/// Whether every page, dialog and language has a picture. Run by `tool/screen_pictures.sh` and not by a plain
/// `flutter test`: two pull requests can each be right and still leave a new dialog without a picture on main,
/// and that must turn only the picture job red, not everybody's tests.
void main() {
  // A debug build adds the server address to these two, so their pictures open the screen directly.
  const openedDirectly = {'/login', '/sign-in'};

  // Mutant: add a page to `appRoutes` and no picture.
  test('every address of the app has a picture', () {
    final addresses = <String>[];
    void walk(List<RouteBase> routes, String parent) {
      for (final route in routes.whereType<GoRoute>()) {
        final path = route.path.startsWith('/') ? route.path : '${parent == '/' ? '' : parent}/${route.path}';
        addresses.add(path);
        walk(route.routes, path);
      }
    }

    walk(appRoutes, '');
    expect(addresses.length, greaterThan(30));
    final opened = [for (final c in screenCatalog) if (c.route != null) Uri.parse(c.route!).path];
    final missing = [
      for (final address in addresses)
        if (!openedDirectly.contains(address) &&
            !opened.any(RegExp('^${address.replaceAll(RegExp(r':\w+'), '[^/]+')}\$').hasMatch))
          address,
    ];
    expect(missing, isEmpty, reason: 'add these to screen_catalog.dart');
  });

  // Mutant: add a dialog or sheet to a screen and no picture.
  test('every place that opens a dialog or sheet is known', () {
    final opener = RegExp(r'\b(showDialog|showModalBottomSheet|showGeneralDialog|showAdaptiveDialog|showCupertinoDialog)\b(<[^(]*>)?\(');
    final found = {
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart'))
          if (opener.allMatches(file.readAsStringSync()).length case final count when count > 0)
            file.path.replaceFirst('lib/', ''): count,
    };
    final changed = [
      for (final file in {...found.keys, ..._dialogsAndSheets.keys})
        if (found[file] != _dialogsAndSheets[file])
          '$file opens ${found[file] ?? 0}, known here: ${_dialogsAndSheets[file] ?? 0}',
    ];
    expect(changed, isEmpty,
        reason: 'Add a picture of the new dialog or sheet to screen_catalog.dart, then correct the number here.');
  });

  // Mutant: add a language to the app and no pictures for it.
  test('every language of the app has pictures', () {
    expect(report.languages.toSet(), kSupportedLanguageCodes.toSet());
    expect({for (final l in AppLocalizations.supportedLocales) l.languageCode}, report.languages.toSet());
    for (final language in report.languages) {
      expect(File('test/screens/pictures/$language.dart').readAsStringSync(), contains("screenPictures('$language')"));
    }
  });
}

/// How many dialogs and sheets each file opens. Each has a picture, except four that the store build never
/// opens: `AddChildDialog` and the internet question (dashboard before P-07), the old alert dialog
/// (`alerts_screen.dart`) and the old app sheet (`child_apps_list.dart`).
const _dialogsAndSheets = <String, int>{
  'features/alerts/alert_detail_p15.dart': 1,
  'features/alerts/alerts_screen.dart': 1,
  'features/auth/mfa_reset_approval_screen.dart': 1,
  'features/auth/mfa_reset_waiting_screen.dart': 1,
  'features/children/about_device_sheet.dart': 1,
  'features/children/add_child_p04_screen.dart': 1,
  'features/children/birth_date_field.dart': 1,
  'features/children/child_apps_list.dart': 2,
  'features/children/child_detail_screen.dart': 3,
  'features/children/consent_screen.dart': 1,
  'features/children/edit_birth_date_sheet.dart': 1,
  'features/children/iphone_app_details_card.dart': 1,
  'features/children/rename_device_sheet.dart': 1,
  'features/content/snippet_vault_modal.dart': 1,
  'features/dashboard/dashboard_screen.dart': 2,
  'features/family/family_screen.dart': 1,
  'features/map/family_map_screen.dart': 2,
  'features/map/location_p13_screen.dart': 1,
  'features/onboarding/setup_child_screen.dart': 1,
  'features/onboarding/setup_done_screen.dart': 1,
  'features/onboarding/setup_routine_screen.dart': 1,
  'features/rules/recommended_protection_dialog.dart': 1,
  'features/rules/rules_editor_screen.dart': 1,
  'features/rules/web_filter_p12_screen.dart': 1,
  'features/settings/digest_prefs_screen.dart': 2,
  'features/settings/notification_levels_screen.dart': 1,
  'features/settings/privacy_screen.dart': 1,
  'features/settings/reauth_dialog.dart': 1,
  'features/settings/recovery_codes_screen.dart': 1,
  'features/settings/settings_screen.dart': 2,
  'features/settings/timezone_question.dart': 2,
  'features/social/chat_identity_uncertainty.dart': 1,
  'features/social/social_screen.dart': 1,
  'widgets/leave_unsaved.dart': 1,
  'widgets/time_entry.dart': 1,
};

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/coach/coach_card_section.dart';
import 'package:familyshield_parent/features/coach/coach_content.dart';
import 'package:familyshield_parent/features/coach/local_help_numbers.dart';
import 'package:familyshield_parent/features/settings/appearance_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/restart_alert_text.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Scans Dart source text for hard-coded user-visible string literals in UI
/// widgets (`Text(...)`, `hintText:`, `labelText:`, `helperText:`, `tooltip:`,
/// `semanticLabel:`, `semanticsLabel:`, `errorText:`, `confirmText:`,
/// `cancelText:`, `helpText:`).
///
/// Interpolation expressions (`${...}` and `$ident`) are stripped before
/// checking for natural-language letters, so pure interpolation wrappers like
/// `'${d.batteryPct}%'` or `'$nextLabel · ${l10n.homeSentToPhone}'` pass while
/// `Text('Hardcoded sentence')` or `hintText: 'Enter email'` fail immediately.
List<String> findHardcodedUiStrings(
  String source, {
  required String relativePath,
  Set<String> allowedLiterals = const {},
}) {
  final prefixPattern = RegExp(
    r'''(?:^|[^\w])(?:Text\s*\(\s*|labelText\s*:\s*|hintText\s*:\s*|helperText\s*:\s*|tooltip\s*:\s*|semanticLabel\s*:\s*|semanticsLabel\s*:\s*|errorText\s*:\s*|confirmText\s*:\s*|cancelText\s*:\s*|helpText\s*:\s*)(?:const\s+)?(['"])''',
  );
  final identInterpolationPattern = RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*');
  final lettersPattern = RegExp(r'[A-Za-z\u0600-\u06FF\u00C0-\u024F]{2,}');

  final offenders = <String>[];
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('//') || trimmed.startsWith('///') || trimmed.startsWith('*')) {
      continue;
    }
    for (final match in prefixPattern.allMatches(line)) {
      final quote = match.group(1)!;
      final start = match.end;
      // Parse string literal respecting escapes and nested `${...}` blocks
      // (which may themselves contain matching quotes such as `.join(' ')`).
      final rawBuf = StringBuffer();
      final staticBuf = StringBuffer();
      var idx = start;
      var interpDepth = 0;
      var closed = false;
      while (idx < line.length) {
        final ch = line[idx];
        if (interpDepth == 0) {
          if (ch == r'\' && idx + 1 < line.length) {
            rawBuf.write(line.substring(idx, idx + 2));
            staticBuf.write(line.substring(idx, idx + 2));
            idx += 2;
            continue;
          }
          if (ch == quote) {
            closed = true;
            break;
          }
          if (ch == r'$' && idx + 1 < line.length && line[idx + 1] == '{') {
            rawBuf.write(r'${');
            interpDepth = 1;
            idx += 2;
            continue;
          }
          rawBuf.write(ch);
          staticBuf.write(ch);
          idx++;
        } else {
          rawBuf.write(ch);
          if (ch == '{') {
            interpDepth++;
          } else if (ch == '}') {
            interpDepth--;
          }
          idx++;
        }
      }
      if (!closed) continue;
      final raw = rawBuf.toString();
      if (allowedLiterals.contains(raw)) continue;
      final staticText = staticBuf.toString().replaceAll(identInterpolationPattern, '').trim();
      if (lettersPattern.hasMatch(staticText)) {
        offenders.add('$relativePath:${i + 1}: "$raw"');
      }
    }
  }
  return offenders;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expectedLocales = <String>['en', 'ar', 'tr', 'ur', 'id', 'ms', 'fr'];
  final nonWesternDigits = RegExp(r'[\u0660-\u0669\u06F0-\u06F9]');

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await configureDateFormatting();
  });

  group('#1148 7-locale ARB parity and R9 Western digits', () {
    Map<String, dynamic> readArb(String code) =>
        jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync()) as Map<String, dynamic>;

    Set<String> messageKeys(Map<String, dynamic> arb) =>
        {for (final k in arb.keys) if (!k.startsWith('@')) k};

    // Mutant: removing any locale ARB file or dropping a code from kSupportedLanguageCodes
    // fails the supportedLocales exact-set assertion.
    test('AppLocalizations.supportedLocales exposes all 7 shipped languages', () {
      final codes = AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet();
      expect(codes, expectedLocales.toSet());
      expect(kSupportedLanguageCodes, expectedLocales);
    });

    // Mutant: deleting any key, blanking a translation, duplicating a key, changing a
    // placeholder name, or inserting an Arabic-Indic/Urdu digit (٠-٩ / ۰-۹) fails here.
    test('all 7 ARB catalogs have 100% key, placeholder, duplicate, and Western-digit parity', () {
      final en = readArb('en');
      final enKeys = messageKeys(en);
      final placeholderPattern = RegExp(r'\{([A-Za-z][A-Za-z0-9_]*)[,}]');
      final duplicateDefPattern = RegExp(r'^  "([^"]+)":', multiLine: true);

      for (final code in expectedLocales) {
        final raw = File('lib/l10n/app_$code.arb').readAsStringSync();
        final seen = <String, int>{};
        for (final m in duplicateDefPattern.allMatches(raw)) {
          seen.update(m.group(1)!, (n) => n + 1, ifAbsent: () => 1);
        }
        final duplicates = [for (final e in seen.entries) if (e.value > 1) e.key];
        expect(duplicates, isEmpty, reason: 'app_$code.arb has duplicate keys: $duplicates');

        final arb = jsonDecode(raw) as Map<String, dynamic>;
        final keys = messageKeys(arb);
        expect(enKeys.difference(keys), isEmpty, reason: 'app_$code.arb missing keys');
        expect(keys.difference(enKeys), isEmpty, reason: 'app_$code.arb extra keys');

        for (final key in enKeys) {
          final value = arb[key] as String?;
          expect(value?.trim(), isNotEmpty, reason: 'app_$code.arb[$key] is empty');
          expect(
            nonWesternDigits.hasMatch(value!),
            isFalse,
            reason: 'R9 violation: non-Western digit in app_$code.arb[$key] = "$value"',
          );
          final enPh = {for (final m in placeholderPattern.allMatches(en[key] as String)) m.group(1)!};
          final locPh = {for (final m in placeholderPattern.allMatches(value)) m.group(1)!};
          expect(locPh, enPh, reason: 'placeholder mismatch in app_$code.arb[$key]');
        }
      }
    });

    // Mutant: breaking AppLocalizations.delegate.load or leaving an alert category unmapped
    // fails here across all 7 languages.
    test('AppLocalizations loads and maps every alert category in all 7 locales', () async {
      for (final code in expectedLocales) {
        final l10n = await AppLocalizations.delegate.load(Locale(code));
        expect(l10n.appName, 'OSRA');
        for (final category in [...serverAlertCategories, 'device_restarted']) {
          final title = l10n.alertTitleFor(category, 'SERVER TITLE', isEnglish: code == 'en');
          expect(title, isNot(l10n.alertTitleGeneric), reason: '$code "$category" fell through to generic');
          expect(l10n.alertCategory(category), isNot(category), reason: '$code "$category" leaked raw key');
        }
      }
    });
  });

  group('#1148 Android & iOS Parent Runner locale wiring', () {
    // Mutant: removing android:localeConfig or dropping any locale from locales_config.xml
    // or values-*/strings.xml fails this test.
    test('Android manifest, locales_config.xml, and values-*/strings.xml declare all 7 locales', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:supportsRtl="true"'));
      expect(manifest, contains('android:localeConfig="@xml/locales_config"'));

      final localesConfig = File('android/app/src/main/res/xml/locales_config.xml').readAsStringSync();
      for (final code in expectedLocales) {
        expect(
          localesConfig,
          contains('android:name="$code"'),
          reason: 'locales_config.xml is missing $code',
        );
      }

      // Android uses legacy `values-in` for Indonesian (ADR-0042 D1).
      const androidResDirs = ['values', 'values-ar', 'values-tr', 'values-ur', 'values-in', 'values-ms', 'values-fr'];
      for (final dir in androidResDirs) {
        final file = File('android/app/src/main/res/$dir/strings.xml');
        expect(file.existsSync(), isTrue, reason: 'Missing ${file.path}');
        expect(file.readAsStringSync(), contains('<string name="app_name">OSRA</string>'));
      }
    });

    // Mutant: dropping a locale from Info.plist, project.pbxproj, or Runner/*.lproj,
    // or reintroducing literal `\\n` in Localizable.strings fails this test.
    test('iOS Info.plist, project.pbxproj, and all 7 Runner/*.lproj catalogs stay in sync', () {
      final infoPlist = File('ios/Runner/Info.plist').readAsStringSync();
      final pbxproj = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();

      for (final code in expectedLocales) {
        expect(infoPlist, contains('<string>$code</string>'), reason: 'Info.plist missing $code');
        expect(pbxproj, contains('path = $code.lproj/Localizable.strings;'), reason: 'pbxproj missing $code Localizable');
        expect(pbxproj, contains('path = $code.lproj/InfoPlist.strings;'), reason: 'pbxproj missing $code InfoPlist');

        final localizable = File('ios/Runner/$code.lproj/Localizable.strings');
        final infoStrings = File('ios/Runner/$code.lproj/InfoPlist.strings');
        expect(localizable.existsSync(), isTrue, reason: 'Missing ${localizable.path}');
        expect(infoStrings.existsSync(), isTrue, reason: 'Missing ${infoStrings.path}');

        final locText = localizable.readAsStringSync();
        expect(locText, contains('"PUSH_ALERT_TITLE"'));
        expect(locText, contains('"PUSH_ALERT_BODY"'));
        expect(locText.contains(r'\\n'), isFalse, reason: '${localizable.path} contains double-escaped \\\\n');

        final infoText = infoStrings.readAsStringSync();
        expect(infoText, contains('"NSLocationWhenInUseUsageDescription"'));
      }
    });
  });

  group('#1148 RTL, Western digits, date formatting, and push language resolution', () {
    // Mutant: reverting `appLocaleFromName`, `isRtlLanguageCode`, `DateFormat.useNativeDigitsByDefaultFor('ur', false)`,
    // or `VisibleAlert.from`'s `localeName: l10n.localeName` fails these checks.
    test('locale_provider helpers and date formatting work with Western digits for all 7 locales', () {
      expect(isRtlLanguageCode('ar'), isTrue);
      expect(isRtlLanguageCode('ur'), isTrue);
      expect(isRtlLanguageCode('ur-PK'), isTrue);
      for (final ltr in ['en', 'tr', 'id', 'ms', 'fr']) {
        expect(isRtlLanguageCode(ltr), isFalse);
      }

      final sampleDate = DateTime(2026, 12, 8, 14, 30);
      for (final code in expectedLocales) {
        expect(appLocaleFromName(code), Locale(code));
        expect(resolveAlertLanguage(code, const Locale('en')), code);
        expect(resolveAlertLanguage('system', Locale(code)), code);
        expect(DateFormat.localeExists(code), isTrue, reason: 'intl missing locale $code');

        final header = formatDayHeader(sampleDate, code);
        expect(header, isNotEmpty);
        expect(
          nonWesternDigits.hasMatch(header),
          isFalse,
          reason: 'R9 violation in formatDayHeader($code): "$header"',
        );
      }
      expect(appLocaleFromName('system'), isNull);
      expect(appLocaleFromName('de'), isNull);
      expect(resolveAlertLanguage(null, const Locale('de')), 'en');
    });

    test('VisibleAlert.from formats device_restarted in each locale (never forcing Arabic on TR/FR/ID/MS/UR)', () {
      final boot = DateTime.utc(2026, 11, 20, 9, 15);
      final now = DateTime.utc(2026, 12, 8, 12, 0);
      final restartAlert = Alert.fromJson({
        'id': 'r-1',
        'severity': 'warning',
        'category': 'device_restarted',
        'title': 'Device restarted',
        'body': 'Pixel 8 restarted',
        'metadata': {
          'model': 'Pixel 8',
          'bootedAt': boot.toIso8601String(),
          'gapMinutes': 45,
          'timeZone': 'UTC',
        },
        'createdAt': boot.toIso8601String(),
        'acknowledged': false,
      });

      final arBody = VisibleAlert.from(
        restartAlert,
        l10n: lookupAppLocalizations(const Locale('ar')),
        isEnglish: false,
        now: now,
      ).body;
      final frBody = VisibleAlert.from(
        restartAlert,
        l10n: lookupAppLocalizations(const Locale('fr')),
        isEnglish: false,
        now: now,
      ).body;
      final urBody = VisibleAlert.from(
        restartAlert,
        l10n: lookupAppLocalizations(const Locale('ur')),
        isEnglish: false,
        now: now,
      ).body;

      expect(frBody, isNot(arBody));
      expect(frBody, isNot(contains('نوفمبر')));
      expect(nonWesternDigits.hasMatch(arBody), isFalse);
      expect(nonWesternDigits.hasMatch(urBody), isFalse);
      expect(
        RestartAlertText.tryFormat(
          restartAlert,
          l10n: lookupAppLocalizations(const Locale('tr')),
          localeName: 'tr',
          now: now,
        ),
        isNot(contains('نوفمبر')),
      );
    });
  });

  group('#1148 Widget rendering across all 7 locales & Urdu RTL', () {
    // Mutant: dropping any language from AppearanceScreen's localeSelector or breaking
    // Urdu RTL directionality fails these widget tests.
    testWidgets('AppearanceScreen selects and persists Urdu (RTL) and French at 320x568 with zero overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = FakeApiClient(standardRoutes());
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: Consumer(
          builder: (context, ref, _) {
            final locale = ref.watch(localeProvider);
            return MaterialApp(
              locale: locale ?? const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const AppearanceScreen(),
            );
          },
        ),
      ));
      await tester.pumpAndSettle();

      // Switch to Urdu (RTL)
      await tester.tap(find.byKey(const ValueKey('localeSelector')));
      await tester.pumpAndSettle();
      for (final autonym in kLanguageAutonyms.values) {
        expect(find.text(autonym), findsWidgets, reason: 'Dropdown missing $autonym');
      }
      await tester.tap(find.text('اردو').last);
      await tester.pumpAndSettle();

      expect(Directionality.of(tester.element(find.byType(Scaffold).first)), TextDirection.rtl);
      expect(tester.takeException(), isNull);
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kAppLocaleKey), 'ur');

      // Switch to French (LTR)
      await tester.tap(find.byKey(const ValueKey('localeSelector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Français').last);
      await tester.pumpAndSettle();

      expect(Directionality.of(tester.element(find.byType(Scaffold).first)), TextDirection.ltr);
      expect(tester.takeException(), isNull);
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kAppLocaleKey), 'fr');
    });

    testWidgets('LoginScreen renders cleanly across all 7 locales with expected directionality', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = FakeApiClient(standardRoutes());
      for (final code in expectedLocales) {
        await tester.pumpWidget(ProviderScope(
          key: ValueKey('login-$code'),
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            const LoginScreen(),
            locale: Locale(code),
            textDirection: isRtlLanguageCode(code) ? TextDirection.rtl : TextDirection.ltr,
          ),
        ));
        await tester.pumpAndSettle();

        expect(
          Directionality.of(tester.element(find.byType(Scaffold).first)),
          isRtlLanguageCode(code) ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(tester.takeException(), isNull, reason: 'Overflow/exception on LoginScreen ($code)');
      }
    });
  });

  group('#1148 No-hardcoded-UI-text source gate', () {
    // Mutant (fail-first self-test): verifying the detector catches newly added hardcoded
    // UI literals so this gate cannot silently pass on an empty regex.
    test('detector catches newly introduced hard-coded UI strings', () {
      const syntheticWidget = '''
        Widget build(BuildContext context) {
          return Column(
            children: [
              const Text('Hardcoded banner copy'),
              TextField(decoration: InputDecoration(hintText: 'Enter child name')),
              IconButton(tooltip: 'Delete item', onPressed: () {}, icon: Icon(Icons.delete)),
              Text('\${d.batteryPct}%'),
            ],
          );
        }
      ''';
      final caught = findHardcodedUiStrings(syntheticWidget, relativePath: 'lib/synthetic.dart');
      expect(caught, hasLength(3));
      expect(caught[0], contains('Hardcoded banner copy'));
      expect(caught[1], contains('Enter child name'));
      expect(caught[2], contains('Delete item'));
    });

    // Mutant: adding any new `Text('...')`, `hintText: '...'`, `labelText: '...'`, or
    // `tooltip: '...'` literal anywhere under `lib/` fails this test immediately.
    test('lib/ has no unlocalized hard-coded user-visible UI text literals', () {
      final libDir = Directory('lib');
      // Only non-translatable brand names, domain placeholders, and native script autonyms.
      const allowedLiterals = <String>{
        'example.com',
        'WhatsApp',
        'English',
        'العربية',
      };
      // Generated localization files and intentional bilingual data catalogs.
      final excludedFiles = <String>{
        'lib/features/settings/timezone_catalog.dart',
        'lib/providers/locale_provider.dart',
      };

      final offenders = <String>[];
      final files = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      for (final file in files) {
        final rel = file.path.replaceAll('\\', '/');
        if (rel.contains('lib/l10n/app_localizations')) continue;
        if (excludedFiles.contains(rel)) continue;
        offenders.addAll(
          findHardcodedUiStrings(
            file.readAsStringSync(),
            relativePath: rel,
            allowedLiterals: allowedLiterals,
          ),
        );
      }

      expect(
        offenders,
        isEmpty,
        reason: 'Hard-coded user-visible UI text found in lib/ — move to ARB:\n${offenders.join('\n')}',
      );
    });
  });

  group('#1148 Coach cards & local help numbers across all 7 locales (Part 2)', () {
    // Mutant: dropping {emergency} from any locale's self-harm or grooming card,
    // leaving a card unlocalized, or putting non-Western digits into hours fails here.
    test('all 12 coach cards and #727 emergency safety invariant hold in all 7 locales', () async {
      for (final code in expectedLocales) {
        final l10n = await AppLocalizations.delegate.load(Locale(code));
        expect(l10n.coachSectionHeading.trim(), isNotEmpty, reason: '$code coachSectionHeading');
        for (final card in allCoachCards) {
          final title = card.titleFor(l10n);
          final body = card.bodyFor(l10n);
          final tips = card.tipsFor(l10n);
          expect(title.trim(), isNotEmpty, reason: '$code ${card.id} title');
          expect(body.trim(), isNotEmpty, reason: '$code ${card.id} body');
          expect(tips, isNotEmpty, reason: '$code ${card.id} tips');
          if (code != 'en') {
            expect(title, isNot(card.title), reason: '$code ${card.id} title fell back to EN');
          }
          for (final text in [title, body, ...tips]) {
            expect(nonWesternDigits.hasMatch(text), isFalse, reason: 'R9 violation in $code ${card.id}: $text');
            if (text.contains('{crisis}') || text.contains('{childProtection}')) {
              expect(
                text.contains('{emergency}'),
                isTrue,
                reason: '#727 invariant violated in $code ${card.id}: $text',
              );
            }
          }
        }
      }
    });

    // Mutant: reversing Qatar's IVR step and opening-hours order, dropping LRI/PDI,
    // or introducing non-Western digits in any locale's help-number clauses fails here.
    test('LocalHelpNumbers clauses, Qatar step order, and opening hours work in all 7 locales', () async {
      final qa = helpNumbersByCountry['QA']!;
      final sa = helpNumbersByCountry['SA']!;
      final bh = helpNumbersByCountry['BH']!;
      for (final code in expectedLocales) {
        final l10n = await AppLocalizations.delegate.load(Locale(code));
        final qaCrisis = qa.crisisClauseFor(l10n);
        expect(qaCrisis, contains('\u206616000\u2069'), reason: '$code QA isolated number');
        final step = qa.stepFor(l10n)!;
        final hours = qa.crisisHoursFor(l10n)!;
        expect(qaCrisis.indexOf(step), lessThan(qaCrisis.indexOf(hours)),
            reason: '$code QA step must precede hours bracket');
        expect(nonWesternDigits.hasMatch(qaCrisis), isFalse, reason: 'R9 violation in $code QA');
        expect(nonWesternDigits.hasMatch(sa.crisisClauseFor(l10n)), isFalse, reason: 'R9 violation in $code SA');
        expect(bh.childProtectionClauseFor(l10n), contains(l10n.helpHoursOpen24h));

        final unknown = LocalHelpNumbers.none.emergencyClauseFor(l10n);
        expect(RegExp(r'\d').hasMatch(unknown), isFalse, reason: '$code unknown emergency has digits');
        expect(unknown.contains('['), isFalse, reason: '$code unknown emergency has placeholder bracket');
      }
    });

    // Mutant: reverting CoachCardSection to EN/AR-only breaks TR/UR/ID/MS/FR rendering
    // or leaves hardcoded English headings in non-English locales.
    testWidgets('CoachCardSection renders localized copy in all 7 locales at 320x568 with zero overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final card = coachCardFor('self_harm');
      for (final code in expectedLocales) {
        final l10n = await AppLocalizations.delegate.load(Locale(code));
        await tester.pumpWidget(localizedTestApp(
          Scaffold(
            key: ValueKey('coach-$code'),
            body: SingleChildScrollView(child: CoachCardSection(card: card)),
          ),
          locale: Locale(code),
          textDirection: isRtlLanguageCode(code) ? TextDirection.rtl : TextDirection.ltr,
        ));
        await tester.pumpAndSettle();

        expect(find.text(l10n.coachSectionHeading), findsOneWidget, reason: '$code heading');
        expect(find.text(card.titleFor(l10n)), findsOneWidget, reason: '$code title');
        await tester.tap(find.text(l10n.coachSectionHeading));
        await tester.pumpAndSettle();

        expect(find.textContaining(card.tipsFor(l10n).first), findsOneWidget, reason: '$code first tip');
        expect(tester.takeException(), isNull, reason: 'Overflow/exception on CoachCardSection ($code)');
      }
    });
  });
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/app_insight_words.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// "About this app" in the parent's own language (osra#2373).
void main() {
  final source =
      File('lib/features/children/app_insight_words.dart').readAsStringSync();
  final codes = RegExp(r"'([a-z_]+)' =>").allMatches(source).map((m) => m[1]!);

  test('every code has its own words in every language', () {
    expect(codes, hasLength(greaterThan(20)));
    final en = lookupAppLocalizations(const Locale('en'));
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      for (final code in codes) {
        final text =
            insightRiskText(l10n, code) ?? insightAlternativeText(l10n, code);
        expect(text, isNotEmpty, reason: '$locale $code');
        if (locale.languageCode != 'en') {
          expect(
              text,
              isNot(insightRiskText(en, code) ??
                  insightAlternativeText(en, code)),
              reason: '$locale $code');
        }
      }
    }
  });

  Future<void> open(WidgetTester tester, Map<String, Object?> insight,
      {Locale locale = const Locale('ar')}) async {
    final api = FakeApiClient({'GET /v1/insights/apps': (_) => insight});
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        Builder(
            builder: (context) => TextButton(
                onPressed: () => showAppInsightSheet(context, 'com.discord'),
                child: const Text('open'))),
        locale: locale,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  const insight = {
    'packageId': 'com.discord',
    'appName': 'Discord',
    'ageRating': '13+',
    'risks': ['Voice chat'],
    'alternatives': ['YouTube Kids', "The app's own parental supervision"],
    'riskCodes': ['voice_chat', 'from_a_newer_server'],
    'alternativeApps': ['YouTube Kids'],
    'alternativeCodes': ['parental_supervision', 'from_a_newer_server'],
  };

  testWidgets(
      'codes are shown in Arabic, names stay, unknown codes show nothing',
      (tester) async {
    await open(tester, insight);
    expect(find.text('الدردشة الصوتية'), findsOneWidget);
    expect(find.text('الإشراف الأبوي في التطبيق نفسه'), findsOneWidget);
    // "13+", never "+13", on a page that reads from the right.
    expect(find.textContaining(ltrIsolate('13+')), findsOneWidget);
    expect(find.text('YouTube Kids'), findsOneWidget);
    expect(find.text('Voice chat'), findsNothing);
    expect(find.textContaining('newer_server'), findsNothing);
  });

  testWidgets('only unknown codes: no empty heading', (tester) async {
    await open(
        tester,
        {
          ...insight,
          'riskCodes': ['from_a_newer_server'],
          'alternativeApps': <String>[],
          'alternativeCodes': <String>[],
        },
        locale: const Locale('en'));
    expect(find.text('Discord'), findsOneWidget);
    expect(find.text('Risks'), findsNothing);
    expect(find.text('Safer alternatives'), findsNothing);
  });

  test('a server from before the codes is told apart from an empty list', () {
    expect(
        AppInsight.fromJson(const {
          'risks': ['a']
        }).riskCodes,
        isNull);
    expect(AppInsight.fromJson(const {'riskCodes': <String>[]}).riskCodes,
        isEmpty);
  });
}

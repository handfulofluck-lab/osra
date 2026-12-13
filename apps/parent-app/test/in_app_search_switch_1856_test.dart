// #1856: Parent "Searches in other apps" (`in_app_search`) switch in MonitoringTogglesSection,
// single default constant, all 7 locked locale strings, and PUT /v1/rules/:childId round-trip.
//
// Mutants:
// - M1: Remove `kInAppSearchKey` from `_draft` or `MonitoringTogglesSection` -> fails switch
//   visibility and PUT payload assertions (`socialMonitoring['in_app_search']`).
// - M2: Change `kDefaultInAppSearchEnabled` without keeping legacy missing-key behavior aligned ->
//   fails the single-constant and legacy-ruleset OFF assertions.
import 'package:familyshield_parent/features/social/social_app_catalog.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
  });

  group('#1856 Parent in_app_search switch', () {
    test('single default constant governs absent key and all 7 locales match Bureau copy verbatim', () async {
      expect(kDefaultInAppSearchEnabled, isFalse);
      expect(inAppSearchEnabled(const {}), kDefaultInAppSearchEnabled);
      expect(inAppSearchEnabled(const {'web_search': true}), kDefaultInAppSearchEnabled);
      expect(inAppSearchEnabled(const {'in_app_search': true}), isTrue);
      expect(inAppSearchEnabled(const {'in_app_search': false}), isFalse);
      expect(socialMonitoringEnabled(const {}, kInAppSearchKey), kDefaultInAppSearchEnabled);
      expect(socialMonitoringEnabled(const {'in_app_search': true}, kInAppSearchKey), isTrue);

      final expected = <String, ({String title, String desc})>{
        'en': (
          title: 'Searches in other apps',
          desc: 'Check searches in apps like games, video and shopping apps. Maps, banking, health and helpline apps are never checked.',
        ),
        'ar': (
          title: 'البحث في التطبيقات الأخرى',
          desc: 'فحص عمليات البحث في تطبيقات مثل الألعاب والفيديو والتسوّق. لا تُفحص أبدًا تطبيقات الخرائط أو البنوك أو الصحة أو خدمات المساعدة.',
        ),
        'fr': (
          title: 'Recherches dans d’autres applications',
          desc: 'Vérifier les recherches dans des applications comme les jeux, la vidéo et les achats. Les applications de cartes, de banque, de santé et d’assistance ne sont jamais vérifiées.',
        ),
        'tr': (
          title: 'Diğer uygulamalardaki aramalar',
          desc: 'Oyun, video ve alışveriş gibi uygulamalardaki aramaları kontrol et. Harita, bankacılık, sağlık ve yardım hattı uygulamaları asla kontrol edilmez.',
        ),
        'ur': (
          title: 'دوسری ایپس میں تلاش',
          desc: 'گیمز، ویڈیو اور شاپنگ جیسی ایپس میں تلاش چیک کریں۔ نقشے، بینکنگ، صحت اور ہیلپ لائن ایپس کبھی چیک نہیں کی جاتیں۔',
        ),
        'id': (
          title: 'Pencarian di aplikasi lain',
          desc: 'Periksa pencarian di aplikasi seperti game, video, dan belanja. Aplikasi peta, perbankan, kesehatan, dan saluran bantuan tidak pernah diperiksa.',
        ),
        'ms': (
          title: 'Carian dalam apl lain',
          desc: 'Semak carian dalam apl seperti permainan, video, dan beli-belah. Apl peta, perbankan, kesihatan, dan talian bantuan tidak pernah disemak.',
        ),
      };

      for (final entry in expected.entries) {
        final l10n = await AppLocalizations.delegate.load(Locale(entry.key));
        expect(l10n.socialInAppSearchTitle, entry.value.title, reason: '${entry.key} socialInAppSearchTitle');
        expect(l10n.socialInAppSearchDesc, entry.value.desc, reason: '${entry.key} socialInAppSearchDesc');
      }
    });

    testWidgets('legacy ruleset starts OFF; toggling ON and tapping Save PUTs socialMonitoring.in_app_search=true', (tester) async {
      Map<String, dynamic>? savedBody;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => {
              'id': 'rs-1',
              'childId': 'child-1',
              'screenTime': {'dailyLimitMinutes': 120},
              'webFilter': {'safeSearchEnforced': true, 'youtubeRestrictedMode': 'strict'},
              'appRules': <dynamic>[],
              'routines': <dynamic>[],
              'socialMonitoring': {'whatsapp': true, 'web_search': true},
            },
        'GET /v1/children/child-1/installed-apps': (_) => {
              'reportedAt': '2026-12-13T10:00:00Z',
              'apps': [
                {'packageId': 'com.whatsapp', 'label': 'WhatsApp', 'isSystem': false},
              ],
            },
        'PUT /v1/rules/child-1': (req) {
          savedBody = Map<String, dynamic>.from(req.data as Map);
          return savedBody!;
        },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light,
            home: const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: MonitoringTogglesSection(childId: 'child-1'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final switchFinder = find.byKey(const ValueKey('socialInAppSearchSwitch'));
      expect(switchFinder, findsOneWidget);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
      expect(find.text('Searches in other apps'), findsOneWidget);

      await tester.ensureVisible(switchFinder);
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      final saveFinder = find.byKey(const ValueKey('socialSaveMonitoring'));
      await tester.ensureVisible(saveFinder);
      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      expect(savedBody, isNotNull);
      final sm = Map<String, dynamic>.from(savedBody!['socialMonitoring'] as Map);
      expect(sm['in_app_search'], isTrue);
      expect(sm['web_search'], isTrue);
      expect(sm['whatsapp'], isTrue);
    });
  });
}

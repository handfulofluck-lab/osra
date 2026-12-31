// #1858: Browser search with unknown engine (`engine: web`) renders dedicated
// browser alert body and localized "Browser" source row across all 7 locales,
// while preserving `google_app`, `in_app`, named engines, and empty-engine fallback.
//
// Mutants:
// - M1: Remove `if (normalizedEngine == 'web') return l10n.alertBodySearchFlaggedBrowser;`
//   in `alert_detail_screen.dart` -> fails `formatGeneralAlertBody` and widget assertions
//   because `web` falls back to `on Browser` / `on Search`.
// - M2: Change `'web' => l10n.searchSourceBrowser` back to `l10n.searchSafetyEngineFallback`
//   in `search_alert_words_section.dart` -> fails `formatSearchEngineLabel` and words-card
//   source-row assertions (`Searched · Search` instead of `Searched · Browser`).
// - M3: Replace empty-engine fallback (`trimmed.isEmpty`) with `searchSourceBrowser` ->
//   fails the empty-engine assertion (`searchSafetyEngineFallback` must stay for empty engines).
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/search_alert_words_section.dart';
import 'package:familyshield_parent/features/content/search_safety_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  Alert makeSearchAlert(String engine) => Alert(
        id: 'a-1858-$engine',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'ai_concern',
        title: 'Search query concern',
        body: 'fallback',
        createdAt: DateTime.utc(2026, 12, 13, 10, 0),
        metadata: {
          'engine': engine,
          'bodyKey': 'alertBodySearchFlagged',
          'bodyParams': {'engine': engine},
        },
      );

  group('#1858 browser search alert body & source row (engine: web)', () {
    test('all 7 locales match locked copy verbatim and route web cleanly', () async {
      final expected = <String, ({String body, String source, String fallback})>{
        'en': (
          body: 'A concerning search was made in the browser.',
          source: 'Browser',
          fallback: 'Search',
        ),
        'ar': (
          body: 'تم إجراء بحث مثير للقلق في المتصفح.',
          source: 'المتصفح',
          fallback: 'بحث',
        ),
        'fr': (
          body: 'Une recherche inquiétante a été faite dans le navigateur.',
          source: 'Navigateur',
          fallback: 'Recherche',
        ),
        'tr': (
          body: 'Tarayıcıda endişe verici bir arama yapıldı.',
          source: 'Tarayıcı',
          fallback: 'Arama',
        ),
        'ur': (
          body: 'براؤزر میں ایک تشویشناک تلاش کی گئی۔',
          source: 'براؤزر',
          fallback: 'تلاش',
        ),
        'id': (
          body: 'Pencarian yang mengkhawatirkan dilakukan di browser.',
          source: 'Browser',
          fallback: 'Pencarian',
        ),
        'ms': (
          body: 'Carian yang membimbangkan telah dibuat dalam pelayar.',
          source: 'Pelayar',
          fallback: 'Carian',
        ),
      };

      for (final entry in expected.entries) {
        final l10n = await AppLocalizations.delegate.load(Locale(entry.key));
        expect(
          l10n.alertBodySearchFlaggedBrowser,
          entry.value.body,
          reason: '${entry.key} alertBodySearchFlaggedBrowser',
        );
        expect(
          l10n.searchSourceBrowser,
          entry.value.source,
          reason: '${entry.key} searchSourceBrowser',
        );
        expect(
          formatSearchEngineLabel('web', l10n),
          entry.value.source,
          reason: '${entry.key} formatSearchEngineLabel(web)',
        );
        expect(
          formatSearchEngineLabel('  WEB  ', l10n),
          entry.value.source,
          reason: '${entry.key} case-insensitive trimmed web',
        );
        expect(
          formatSearchEngineLabel('', l10n),
          entry.value.fallback,
          reason: '${entry.key} empty engine preserves searchSafetyEngineFallback',
        );
        expect(
          formatSearchEngineLabel('   ', l10n),
          entry.value.fallback,
          reason: '${entry.key} whitespace engine preserves searchSafetyEngineFallback',
        );
        expect(
          formatGeneralAlertBody(makeSearchAlert('web'), l10n: l10n, localeName: entry.key),
          entry.value.body,
          reason: '${entry.key} formatGeneralAlertBody(web)',
        );
        expect(
          formatGeneralAlertBody(makeSearchAlert(' WEB '), l10n: l10n, localeName: entry.key),
          entry.value.body,
          reason: '${entry.key} formatGeneralAlertBody( WEB )',
        );
      }
    });

    test('google_app, in_app, and named-engine alert bodies remain unchanged', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final ar = await AppLocalizations.delegate.load(const Locale('ar'));
      final fr = await AppLocalizations.delegate.load(const Locale('fr'));

      expect(
        formatGeneralAlertBody(makeSearchAlert('google_app'), l10n: en, localeName: 'en'),
        'A concerning search was made in the Google app.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('google_app'), l10n: ar, localeName: 'ar'),
        'تم إجراء بحث مثير للقلق في تطبيق Google.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('google_app'), l10n: fr, localeName: 'fr'),
        'Une recherche inquiétante a été faite dans l’application Google.',
      );

      expect(
        formatGeneralAlertBody(makeSearchAlert('in_app'), l10n: en, localeName: 'en'),
        'A concerning search was made inside an app.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('in_app'), l10n: ar, localeName: 'ar'),
        'تم إجراء بحث مثير للقلق داخل أحد التطبيقات.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('in_app'), l10n: fr, localeName: 'fr'),
        'Une recherche inquiétante a été faite dans une application.',
      );

      expect(
        formatGeneralAlertBody(makeSearchAlert('google'), l10n: en, localeName: 'en'),
        'A concerning search was made on \u2068Google\u2069.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('youtube'), l10n: ar, localeName: 'ar'),
        'تم إجراء بحث مثير للقلق على \u2068YouTube\u2069.',
      );
      expect(
        formatGeneralAlertBody(makeSearchAlert('bing'), l10n: fr, localeName: 'fr'),
        'Une recherche inquiétante a été faite sur \u2068Bing\u2069.',
      );
    });

    testWidgets('AlertDetailScreen renders browser body and Browser source row in EN and AR', (tester) async {
      Future<void> verifyBrowserDetail({
        required Locale locale,
        required String expectedBody,
        required String expectedWordsHeader,
        required String expectedAdditionalSource,
        required String forbiddenBodyFragment,
        required String forbiddenWordsHeader,
      }) async {
        final alert = Alert(
          id: 'alert-1858-web-${locale.languageCode}',
          childId: 'child-1',
          deviceId: 'dev-1',
          severity: 'warning',
          category: 'ai_concern',
          title: 'Search query concern',
          body: 'A concerning search was made on Search.',
          createdAt: DateTime.utc(2026, 12, 13, 10, 0),
          metadata: {
            'engine': 'web',
            'bodyKey': 'alertBodySearchFlagged',
            'bodyParams': {'engine': 'web'},
            'concernTypes': ['substance_use'],
            'primarySocialEventId': 'ev-web-1',
            'latestSourceEventId': 'ev-web-2',
            'sourceEventIds': ['ev-web-1', 'ev-web-2'],
            'flaggedCount': 2,
          },
        );
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/alerts/${alert.id}/searches': (_) => {
                'alertId': alert.id,
                'childId': 'child-1',
                'engine': 'web',
                'items': [
                  {
                    'id': 'ev-web-1',
                    'engine': 'web',
                    'query': locale.languageCode == 'ar' ? 'أين أشتري فيب' : 'where to buy vape',
                    'severity': 'warning',
                    'concernTypes': ['substance_use'],
                    'createdAt': '2026-12-13T10:00:00Z',
                  },
                  {
                    'id': 'ev-web-2',
                    'engine': 'web',
                    'query': locale.languageCode == 'ar' ? 'نكهات فيب' : 'vape flavors',
                    'severity': 'warning',
                    'concernTypes': ['substance_use'],
                    'createdAt': '2026-12-13T10:02:00Z',
                  },
                ],
              },
        });
        final router = GoRouter(
          initialLocation: '/alerts/${alert.id}',
          routes: [
            GoRoute(
              path: '/alerts/:id',
              builder: (_, __) => AlertDetailScreen(
                alertId: alert.id,
                initialAlert: alert,
                nowProvider: () => DateTime.utc(2026, 12, 13, 10, 5),
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp.router(
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(expectedBody), findsOneWidget);
        expect(find.text(expectedWordsHeader), findsOneWidget);
        expect(find.text(expectedAdditionalSource), findsOneWidget);
        expect(find.textContaining(forbiddenBodyFragment), findsNothing);
        expect(find.text(forbiddenWordsHeader), findsNothing);
      }

      await verifyBrowserDetail(
        locale: const Locale('en'),
        expectedBody: 'A concerning search was made in the browser.',
        expectedWordsHeader: 'Searched · \u2068Browser\u2069',
        expectedAdditionalSource: '\u2068Browser\u2069',
        forbiddenBodyFragment: 'made on Search',
        forbiddenWordsHeader: 'Searched · \u2068Search\u2069',
      );

      await verifyBrowserDetail(
        locale: const Locale('ar'),
        expectedBody: 'تم إجراء بحث مثير للقلق في المتصفح.',
        expectedWordsHeader: 'عبارة البحث · \u2068المتصفح\u2069',
        expectedAdditionalSource: '\u2068المتصفح\u2069',
        forbiddenBodyFragment: 'على \u2068بحث\u2069',
        forbiddenWordsHeader: 'عبارة البحث · \u2068بحث\u2069',
      );
    });

    testWidgets('SearchSafetyScreen and SearchActivityGroup show Browser for web and keep Search for empty engine', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/content/searches': (_) => {
              'items': [
                {
                  'id': 's-web',
                  'engine': 'web',
                  'query': 'study tips',
                  'severity': 'info',
                  'concernTypes': <String>[],
                  'createdAt': '2026-12-13T10:00:00Z',
                },
                {
                  'id': 's-empty',
                  'engine': '',
                  'query': 'homework help',
                  'severity': 'info',
                  'concernTypes': <String>[],
                  'createdAt': '2026-12-13T10:01:00Z',
                },
              ],
            },
      });

      for (final pair in const [
        (locale: Locale('en'), webLabel: 'Browser · ', emptyLabel: 'Search · '),
        (locale: Locale('ar'), webLabel: 'المتصفح · ', emptyLabel: 'بحث · '),
      ]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              locale: pair.locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light,
              home: const SearchSafetyScreen(childId: 'child-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining(pair.webLabel), findsOneWidget);
        expect(find.textContaining(pair.emptyLabel), findsOneWidget);
      }

      // SearchActivityGroup in Social tab
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
          home: Scaffold(
            body: SearchActivityGroup(
              searches: [
                SocialConcernEvent(
                  id: 'se-web',
                  app: 'search:web',
                  contact: 'web',
                  severity: 'info',
                  preview: 'weather today',
                  concernTypes: const [],
                  createdAt: DateTime.utc(2026, 12, 13, 10, 0),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('المتصفح'), findsOneWidget);
      expect(find.text('بحث'), findsNothing);
    });
  });
}

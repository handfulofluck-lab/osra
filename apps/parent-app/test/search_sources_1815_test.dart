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

  group('#1815 search source localization & bidi isolation', () {
    test('all 7 locales match locked copy verbatim for the 4 new keys', () async {
      final expected = <String, ({String googleApp, String inApp, String bodyInApp, String bodyGoogleApp})>{
        'en': (
          googleApp: 'Google app',
          inApp: 'In-app search',
          bodyInApp: 'A concerning search was made inside an app.',
          bodyGoogleApp: 'A concerning search was made in the Google app.',
        ),
        'ar': (
          googleApp: 'تطبيق Google',
          inApp: 'البحث داخل التطبيق',
          bodyInApp: 'تم إجراء بحث مثير للقلق داخل أحد التطبيقات.',
          bodyGoogleApp: 'تم إجراء بحث مثير للقلق في تطبيق Google.',
        ),
        'fr': (
          googleApp: 'Application Google',
          inApp: 'Recherche dans l’application',
          bodyInApp: 'Une recherche inquiétante a été faite dans une application.',
          bodyGoogleApp: 'Une recherche inquiétante a été faite dans l’application Google.',
        ),
        'tr': (
          googleApp: 'Google uygulaması',
          inApp: 'Uygulama içi arama',
          bodyInApp: 'Bir uygulamanın içinde endişe verici bir arama yapıldı.',
          bodyGoogleApp: 'Google uygulamasında endişe verici bir arama yapıldı.',
        ),
        'ur': (
          googleApp: 'گوگل ایپ',
          inApp: 'ایپ کے اندر تلاش',
          bodyInApp: 'کسی ایپ کے اندر تشویشناک تلاش کی گئی۔',
          bodyGoogleApp: 'گوگل ایپ میں ایک تشویشناک تلاش کی گئی۔',
        ),
        'id': (
          googleApp: 'Aplikasi Google',
          inApp: 'Pencarian dalam aplikasi',
          bodyInApp: 'Pencarian yang mengkhawatirkan dilakukan di dalam aplikasi.',
          bodyGoogleApp: 'Pencarian yang mengkhawatirkan dilakukan di aplikasi Google.',
        ),
        'ms': (
          googleApp: 'Apl Google',
          inApp: 'Carian dalam apl',
          bodyInApp: 'Carian yang membimbangkan telah dibuat dalam apl.',
          bodyGoogleApp: 'Carian yang membimbangkan telah dibuat dalam apl Google.',
        ),
      };

      for (final entry in expected.entries) {
        final l10n = await AppLocalizations.delegate.load(Locale(entry.key));
        expect(l10n.searchSourceGoogleApp, entry.value.googleApp, reason: '${entry.key} searchSourceGoogleApp');
        expect(l10n.searchSourceInApp, entry.value.inApp, reason: '${entry.key} searchSourceInApp');
        expect(l10n.alertBodySearchFlaggedInApp, entry.value.bodyInApp, reason: '${entry.key} alertBodySearchFlaggedInApp');
        expect(
          l10n.alertBodySearchFlaggedGoogleApp,
          entry.value.bodyGoogleApp,
          reason: '${entry.key} alertBodySearchFlaggedGoogleApp',
        );
        expect(formatSearchEngineLabel('google_app', l10n), entry.value.googleApp);
        expect(formatSearchEngineLabel('in_app', l10n), entry.value.inApp);
        expect(formatSearchEngineLabel('web', l10n), l10n.searchSourceBrowser);
        expect(formatSearchEngineLabel('', l10n), l10n.searchSafetyEngineFallback);
      }
    });

    test('formatSearchEngineLabel formats all named engines and monitored apps cleanly', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(formatSearchEngineLabel('google', en), 'Google');
      expect(formatSearchEngineLabel('youtube', en), 'YouTube');
      expect(formatSearchEngineLabel('startpage', en), 'Startpage');
      expect(formatSearchEngineLabel('whatsapp', en), 'WhatsApp');
      expect(formatSearchEngineLabel('instagram', en), 'Instagram');
      expect(formatSearchEngineLabel('tiktok', en), 'TikTok');
      expect(formatSearchEngineLabel('snapchat', en), 'Snapchat');
      expect(formatSearchEngineLabel('twitter', en), 'X');
      expect(formatSearchEngineLabel('discord', en), 'Discord');
      expect(formatSearchEngineLabel('line', en), 'LINE');
      expect(formatSearchEngineLabel('telegram', en), 'Telegram');
      expect(formatSearchEngineLabel('reddit', en), 'Reddit');
      expect(formatSearchEngineLabel('messenger', en), 'Messenger');
      expect(formatSearchEngineLabel('facebook', en), 'Facebook');
    });

    test('alert body covers dedicated google_app body, generic engine FSI body, and unchanged in_app body', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final ar = await AppLocalizations.delegate.load(const Locale('ar'));

      Alert makeAlert(String engine) => Alert(
            id: 'a-$engine',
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

      // Generic website/search-engine body uses firstStrongIsolate (FSI..PDI, not LRI)
      final enGoogle = formatGeneralAlertBody(makeAlert('google'), l10n: en, localeName: 'en');
      expect(enGoogle, 'A concerning search was made on \u2068Google\u2069.');
      final arGoogle = formatGeneralAlertBody(makeAlert('google'), l10n: ar, localeName: 'ar');
      expect(arGoogle, 'تم إجراء بحث مثير للقلق على \u2068Google\u2069.');
      expect(arGoogle.contains('\u2066'), isFalse);
      // #1858: unknown-engine browser searches (`web`) use the dedicated browser body.
      final arWeb = formatGeneralAlertBody(makeAlert('web'), l10n: ar, localeName: 'ar');
      expect(arWeb, 'تم إجراء بحث مثير للقلق في المتصفح.');
      expect(arWeb.contains('\u2066'), isFalse);

      // google_app uses dedicated body copy (no engine placeholder / isolate needed)
      expect(
        formatGeneralAlertBody(makeAlert('google_app'), l10n: en, localeName: 'en'),
        'A concerning search was made in the Google app.',
      );
      expect(
        formatGeneralAlertBody(makeAlert('google_app'), l10n: ar, localeName: 'ar'),
        'تم إجراء بحث مثير للقلق في تطبيق Google.',
      );

      // in_app uses dedicated body copy unchanged
      expect(
        formatGeneralAlertBody(makeAlert('in_app'), l10n: en, localeName: 'en'),
        'A concerning search was made inside an app.',
      );
      expect(
        formatGeneralAlertBody(makeAlert('in_app'), l10n: ar, localeName: 'ar'),
        'تم إجراء بحث مثير للقلق داخل أحد التطبيقات.',
      );
    });

    testWidgets('AlertDetailScreen renders google_app and in_app labels cleanly in EN and AR', (tester) async {
      Future<void> verifyDetail({
        required Locale locale,
        required String engine,
        required String expectedBody,
        required String expectedWordsHeader,
      }) async {
        final alert = Alert(
          id: 'alert-$engine-${locale.languageCode}',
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
            'concernTypes': ['substance_use'],
            'primarySocialEventId': 'ev-1',
            'latestSourceEventId': 'ev-1',
            'sourceEventIds': ['ev-1'],
            'flaggedCount': 1,
          },
        );
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/alerts/${alert.id}/searches': (_) => {
                'alertId': alert.id,
                'childId': 'child-1',
                'engine': engine,
                'items': [
                  {
                    'id': 'ev-1',
                    'engine': engine,
                    'query': 'vape shop',
                    'severity': 'warning',
                    'concernTypes': ['substance_use'],
                    'createdAt': '2026-12-13T10:00:00Z',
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
        expect(find.textContaining('Google_app'), findsNothing);
        expect(find.textContaining('In_app'), findsNothing);
      }

      await verifyDetail(
        locale: const Locale('en'),
        engine: 'google_app',
        expectedBody: 'A concerning search was made in the Google app.',
        expectedWordsHeader: 'Searched · \u2068Google app\u2069',
      );
      await verifyDetail(
        locale: const Locale('ar'),
        engine: 'google_app',
        expectedBody: 'تم إجراء بحث مثير للقلق في تطبيق Google.',
        expectedWordsHeader: 'عبارة البحث · \u2068تطبيق Google\u2069',
      );
      await verifyDetail(
        locale: const Locale('en'),
        engine: 'in_app',
        expectedBody: 'A concerning search was made inside an app.',
        expectedWordsHeader: 'Searched · \u2068In-app search\u2069',
      );
      await verifyDetail(
        locale: const Locale('ar'),
        engine: 'in_app',
        expectedBody: 'تم إجراء بحث مثير للقلق داخل أحد التطبيقات.',
        expectedWordsHeader: 'عبارة البحث · \u2068البحث داخل التطبيق\u2069',
      );
    });

    testWidgets('SearchSafetyScreen and SearchActivityGroup format google_app and in_app without raw underscores', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/content/searches': (_) => {
              'items': [
                {
                  'id': 's-1',
                  'engine': 'google_app',
                  'query': 'study tips',
                  'severity': 'info',
                  'concernTypes': <String>[],
                  'createdAt': '2026-12-13T10:00:00Z',
                },
                {
                  'id': 's-2',
                  'engine': 'in_app',
                  'query': 'sneakers',
                  'severity': 'warning',
                  'concernTypes': ['gambling'],
                  'createdAt': '2026-12-13T10:01:00Z',
                },
              ],
            },
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light,
            home: const SearchSafetyScreen(childId: 'child-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('تطبيق Google'), findsOneWidget);
      expect(find.textContaining('البحث داخل التطبيق'), findsOneWidget);
      expect(find.textContaining('Google_app'), findsNothing);
      expect(find.textContaining('In_app'), findsNothing);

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
                  id: 'se-1',
                  app: 'search:google_app',
                  contact: 'google_app',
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
      expect(find.text('تطبيق Google'), findsOneWidget);
      expect(find.textContaining('Google_app'), findsNothing);
    });
  });
}

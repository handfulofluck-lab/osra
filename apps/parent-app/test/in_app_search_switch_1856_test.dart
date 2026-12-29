// #1856 / osra-security#157: Parent "Searches in other apps" (`in_app_search`) switch in
// MonitoringTogglesSection, single default constant, all 7 locked locale strings, PUT round-trip,
// and multi-client consent-state preservation when another guardian opts out.
//
// Mutants:
// - M1: Remove `kInAppSearchKey` from `MonitoringTogglesSection` -> fails switch visibility and
//   PUT payload assertions (`socialMonitoring['in_app_search']`).
// - M2: Change `kDefaultInAppSearchEnabled` without keeping legacy missing-key behavior aligned ->
//   fails the single-constant and legacy-ruleset OFF assertions.
// - M3: Copy `in_app_search` into a sticky `_draft` on first load that survives provider refreshes
//   or skips re-fetching latest rules on Save -> fails the multi-client opt-out preservation tests.
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/social/social_app_catalog.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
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

    for (final scale in [1.0, 2.0]) {
      testWidgets('legacy ruleset starts OFF; toggling ON and tapping Save PUTs socialMonitoring.in_app_search=true at ${scale}x text', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
          'GET /v1/devices/dev-1/apps': (_) => {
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
        // Breaks when the name that stands above the switch at large text is no longer read with it.
        expect(tester.getSemantics(switchFinder).label, contains('Searches in other apps'));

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
    }

    testWidgets('stale screen saving another toggle preserves a co-guardian opt-out (osra-security#157)', (tester) async {
      var serverRulesVersion = 1;
      var serverSocial = <String, bool>{'whatsapp': true, 'in_app_search': true};
      final savedBodies = <Map<String, dynamic>>[];

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => {
              'id': 'rs-1',
              'childId': 'child-1',
              'rulesVersion': serverRulesVersion,
              'screenTime': {'dailyLimitMinutes': 120},
              'webFilter': {'safeSearchEnforced': true, 'youtubeRestrictedMode': 'strict'},
              'appRules': <dynamic>[],
              'routines': <dynamic>[],
              'socialMonitoring': Map<String, bool>.from(serverSocial),
            },
        'GET /v1/devices/dev-1/apps': (_) => {
              'reportedAt': '2026-12-13T10:00:00Z',
              'apps': [
                {'packageId': 'com.whatsapp', 'label': 'WhatsApp', 'isSystem': false},
              ],
            },
        'PUT /v1/rules/child-1': (req) {
          final body = Map<String, dynamic>.from(req.data as Map);
          savedBodies.add(body);
          serverRulesVersion += 1;
          serverSocial = Map<String, bool>.from(
            (body['socialMonitoring'] as Map).map((k, v) => MapEntry(k.toString(), v == true)),
          );
          return {...body, 'rulesVersion': serverRulesVersion};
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

      // Guardian A loaded when in_app_search was ON.
      final switchFinder = find.byKey(const ValueKey('socialInAppSearchSwitch'));
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      // Guardian B turns in_app_search OFF on the server while Guardian A stays on the old screen.
      serverRulesVersion = 2;
      serverSocial = {'whatsapp': true, 'in_app_search': false};

      // Guardian A toggles ONLY WhatsApp off (never touches in_app_search) and taps Save.
      final waFinder = find.byKey(const ValueKey('socialAppRow-whatsapp'));
      await tester.ensureVisible(waFinder);
      await tester.tap(waFinder);
      await tester.pumpAndSettle();

      final saveFinder = find.byKey(const ValueKey('socialSaveMonitoring'));
      await tester.ensureVisible(saveFinder);
      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      expect(savedBodies, hasLength(1));
      final sm = Map<String, dynamic>.from(savedBodies.single['socialMonitoring'] as Map);
      expect(sm['whatsapp'], isFalse);
      expect(sm['in_app_search'], isFalse, reason: 'Stale screen must never re-enable a saved opt-out');
      expect(savedBodies.single['expectedRulesVersion'], 2);
      // After save invalidates rulesProvider, the switch reflects the opt-out.
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
    });

    testWidgets('provider refresh updates untouched in_app_search switch and 409 conflict retries without clobbering opt-out', (tester) async {
      var serverRulesVersion = 1;
      var serverSocial = <String, bool>{'whatsapp': true, 'in_app_search': true};
      var putAttempts = 0;
      final savedBodies = <Map<String, dynamic>>[];

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => {
              'id': 'rs-1',
              'childId': 'child-1',
              'rulesVersion': serverRulesVersion,
              'screenTime': {'dailyLimitMinutes': 120},
              'webFilter': {'safeSearchEnforced': true, 'youtubeRestrictedMode': 'strict'},
              'appRules': <dynamic>[],
              'routines': <dynamic>[],
              'socialMonitoring': Map<String, bool>.from(serverSocial),
            },
        'GET /v1/devices/dev-1/apps': (_) => {
              'reportedAt': '2026-12-13T10:00:00Z',
              'apps': [
                {'packageId': 'com.whatsapp', 'label': 'WhatsApp', 'isSystem': false},
              ],
            },
        'PUT /v1/rules/child-1': (req) {
          putAttempts += 1;
          final body = Map<String, dynamic>.from(req.data as Map);
          if (putAttempts == 1) {
            // Simulate Guardian B racing in between GET and PUT to disable in_app_search.
            serverRulesVersion = 3;
            serverSocial = {'whatsapp': true, 'in_app_search': false};
            return const FakeHttpError(409, {'error': 'rules_version_conflict', 'currentRulesVersion': 3});
          }
          savedBodies.add(body);
          serverRulesVersion += 1;
          serverSocial = Map<String, bool>.from(
            (body['socialMonitoring'] as Map).map((k, v) => MapEntry(k.toString(), v == true)),
          );
          return {...body, 'rulesVersion': serverRulesVersion};
        },
      });

      final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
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
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      // 1. Provider refresh updates untouched switch immediately (no sticky draft).
      serverRulesVersion = 2;
      serverSocial = {'whatsapp': true, 'in_app_search': false};
      container.invalidate(rulesProvider('child-1'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

      // 2. Even if server had it ON before save and a co-guardian races with a 409 conflict to turn it OFF,
      //    retry re-fetches and preserves in_app_search=false while applying WhatsApp=false.
      serverSocial = {'whatsapp': true, 'in_app_search': true};
      final waFinder = find.byKey(const ValueKey('socialAppRow-whatsapp'));
      await tester.ensureVisible(waFinder);
      await tester.tap(waFinder);
      await tester.pumpAndSettle();

      final saveFinder = find.byKey(const ValueKey('socialSaveMonitoring'));
      await tester.ensureVisible(saveFinder);
      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      expect(putAttempts, 2);
      expect(savedBodies, hasLength(1));
      final sm = Map<String, dynamic>.from(savedBodies.single['socialMonitoring'] as Map);
      expect(sm['whatsapp'], isFalse);
      expect(sm['in_app_search'], isFalse);
      expect(savedBodies.single['expectedRulesVersion'], 3);
    });

    testWidgets('stale ContactAllowlistSection save PATCHes only contactAllowlist and preserves co-guardian opt-out (osra-security#157)', (tester) async {
      // Mutant: send full-ruleset PUT from stale provider snapshot in ContactAllowlistSection._save ->
      // fails PUT-isEmpty check and overwrites serverSocial['in_app_search'] back to true.
      var serverSocial = <String, bool>{'whatsapp': true, 'in_app_search': true};
      var serverAllowlist = <String>[];

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => {
              'id': 'rs-1',
              'childId': 'child-1',
              'rulesVersion': 2,
              'screenTime': {'dailyLimitMinutes': 120},
              'webFilter': {'safeSearchEnforced': true, 'youtubeRestrictedMode': 'strict'},
              'appRules': <dynamic>[],
              'routines': <dynamic>[],
              'socialMonitoring': Map<String, bool>.from(serverSocial),
              'contactAllowlist': List<String>.from(serverAllowlist),
            },
        'PATCH /v1/rules/child-1': (req) {
          final body = Map<String, dynamic>.from(req.data as Map);
          if (body.containsKey('contactAllowlist')) {
            serverAllowlist = List<String>.from(body['contactAllowlist'] as List);
          }
          if (body.containsKey('socialMonitoring')) {
            serverSocial = {
              ...serverSocial,
              ...Map<String, bool>.from(
                (body['socialMonitoring'] as Map).map((k, v) => MapEntry(k.toString(), v == true)),
              ),
            };
          }
          return {'ok': true};
        },
        'PUT /v1/rules/child-1': (req) {
          final body = Map<String, dynamic>.from(req.data as Map);
          serverSocial = Map<String, bool>.from(
            (body['socialMonitoring'] as Map).map((k, v) => MapEntry(k.toString(), v == true)),
          );
          return {'ok': true};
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
                child: AllowlistSection(childId: 'child-1'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Co-guardian turns in_app_search OFF on the server while Guardian A stays on the old screen.
      serverSocial = {'whatsapp': true, 'in_app_search': false};

      await tester.enterText(find.byType(TextField), '+1 555 123 4567');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save allowlist'));
      await tester.pumpAndSettle();

      expect(api.calls('PUT', '/v1/rules/child-1'), isEmpty);
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      // The list still travels alone. The version is the one the list on screen was built on, so the server can
      // refuse a copy that another guardian's save overtook.
      expect(patches.single.body, {'contactAllowlist': ['15551234567'], 'expectedRulesVersion': 2});
      expect(serverAllowlist, ['15551234567']);
      expect(serverSocial['in_app_search'], isFalse);
    });

    testWidgets('install-request Block in AlertsScreen PATCHes only appRules and preserves co-guardian opt-out (osra-security#157)', (tester) async {
      // Mutant: send full-ruleset PUT in AlertsScreen._blockRequestedApp -> fails PUT-isEmpty check
      // and can clobber a concurrent co-guardian opt-out.
      var serverSocial = <String, bool>{'whatsapp': true, 'in_app_search': false};
      final api = FakeApiClient({
        ...standardRoutes(alerts: [
          {
            ...alertJson('i1', 'info', 'install_request', 'New app installed', DateTime.now()),
            'metadata': {'packageId': 'com.vile.app', 'appName': 'Vile App'},
          },
        ]),
        'GET /v1/rules/child-1': (_) => {
              ...ruleSetPayload('child-1'),
              'rulesVersion': 3,
              // Simulate a stale GET returning true before the co-guardian's opt-out landed.
              'socialMonitoring': {'whatsapp': true, 'in_app_search': true},
            },
        'PATCH /v1/rules/child-1': (req) {
          final body = Map<String, dynamic>.from(req.data as Map);
          if (body.containsKey('socialMonitoring')) {
            serverSocial = {
              ...serverSocial,
              ...Map<String, bool>.from(
                (body['socialMonitoring'] as Map).map((k, v) => MapEntry(k.toString(), v == true)),
              ),
            };
          }
          return {'ok': true};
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
            home: const AlertsScreen(),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();

      await tester.tap(find.text('New app installed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Block this app'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();

      expect(api.calls('PUT', '/v1/rules/child-1'), isEmpty);
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      expect(patches.single.body.keys, ['appRules', 'expectedRulesVersion']);
      expect(serverSocial['in_app_search'], isFalse);
    });
  });
}

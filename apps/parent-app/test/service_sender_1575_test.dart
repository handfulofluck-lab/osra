import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/coach/coach_card_section.dart';
import 'package:familyshield_parent/features/coach/coach_content.dart';
import 'package:familyshield_parent/features/content/snippet_vault_modal.dart';
import 'package:familyshield_parent/features/social/social_direction.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1575 point 2: service/operator sender address handling in Parent app.
///
/// Mutants killed:
/// - `showsHelpBlockAction` ignoring `senderIsService`: service routine, critical threat, and protected rows fail.
/// - `coachCardForSender` ignoring `senderIsService`: service warning cyberbullying/hate_speech rows fail.
/// - `coachCardForSender` hiding protected cards for a service: self_harm/grooming/sexual_content rows fail.
/// - `coachCardForSender` ignoring `severity == 'critical'`: service critical-threat row fails (Claude 8021309838).
/// - `alertSenderIsService` guessing from uppercase/company display names: "DAD" and "MOBILECO" (`false`) rows fail.
/// - `alertSenderIsService` taking only the newest event: mixed-group fail-safe row fails.
/// - Omitting `senderIsService` changing behavior: legacy omitted-field + uncertain-sender rows fail.

Alert _smsAlert({
  required String contact,
  required List<String> concernTypes,
  bool? senderIsService,
  String? severity,
  String? flaggedDirection = 'inbound',
  bool contactUncertain = false,
  String app = 'sms',
  bool grouped = false,
}) =>
    Alert(
      id: 'alert-1575',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: severity ??
          (concernTypes.any((c) => c == 'self_harm' || c == 'grooming') ? 'critical' : 'warning'),
      category: 'social_concern',
      title: 'Social concern in SMS',
      body: '',
      createdAt: DateTime.utc(2026, 12, 24, 6, 39),
      metadata: {
        'app': app,
        'contact': contact,
        'concernTypes': concernTypes,
        if (flaggedDirection != null) 'flaggedDirection': flaggedDirection,
        if (senderIsService != null) 'senderIsService': senderIsService,
        if (contactUncertain) 'contactUncertain': true,
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-1',
        'socialMessageCount': grouped ? 2 : 1,
        if (grouped) 'sourceEventIds': ['ev-2', 'ev-1'],
      },
    );

FakeApiClient _api({
  required String contact,
  required String preview,
  required List<String> concernTypes,
  bool? senderIsService,
  bool? olderSenderIsService,
  String severity = 'warning',
  String? flaggedDirection = 'inbound',
  bool contactUncertain = false,
  String app = 'sms',
  bool includeOlder = false,
}) =>
    FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Zaid', 'birthYear': 2014},
          ],
          'devices': [
            {
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Redmi Note',
              'status': 'online',
            },
          ],
        },
      ),
      'GET /v1/social/events': (_) => {
            'items': [
              {
                'id': 'ev-1',
                'childId': 'child-1',
                'app': app,
                'contact': contact,
                'preview': preview,
                'severity': severity,
                'concernTypes': concernTypes,
                'createdAt': '2026-12-24T06:39:00Z',
                if (flaggedDirection != null) 'flaggedDirection': flaggedDirection,
                if (senderIsService != null) 'senderIsService': senderIsService,
                if (contactUncertain) 'contactUncertain': true,
              },
              if (includeOlder)
                {
                  'id': 'ev-2',
                  'childId': 'child-1',
                  'app': app,
                  'contact': contact,
                  'preview': 'Earlier line',
                  'severity': severity,
                  'concernTypes': concernTypes,
                  'createdAt': '2026-12-24T06:30:00Z',
                  if (flaggedDirection != null) 'flaggedDirection': flaggedDirection,
                  if (olderSenderIsService != null) 'senderIsService': olderSenderIsService,
                },
            ],
          },
    });

Widget _detail({
  required FakeApiClient api,
  required Alert alert,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
  bool p15 = true,
}) {
  final router = GoRouter(
    initialLocation: '/alerts/alert-1575',
    routes: [
      GoRoute(
        path: '/alerts/:id',
        builder: (_, s) => AlertDetailScreen(
          alertId: s.pathParameters['id']!,
          initialAlert: alert,
          nowProvider: () => DateTime.utc(2026, 12, 24, 7, 0),
        ),
      ),
      GoRoute(path: '/alerts', builder: (_, __) => const Scaffold(body: Text('ALERTS'))),
      GoRoute(path: '/child/:id/social', builder: (_, __) => const Scaffold(body: Text('SOCIAL'))),
      GoRoute(path: '/child/:id/rules', builder: (_, __) => const Scaffold(body: Text('RULES'))),
    ],
  );
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p15AlertDetailEnabledProvider.overrideWithValue(p15),
    ],
    child: RepaintBoundary(
      key: const ValueKey('frameRoot'),
      child: MaterialApp.router(
        locale: locale,
        theme: withFrameFonts(AppTheme.light),
        darkTheme: withFrameFonts(AppTheme.dark),
        themeMode: themeMode,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        routerConfig: router,
      ),
    ),
  );
}

void main() {
  setUpAll(loadFrameFonts);

  group('#1575 service-sender unit rules', () {
    test('showsHelpBlockAction hides block for service even on grooming/self_harm/sexual_content/critical', () {
      for (final concern in const ['cyberbullying', 'hate_speech', 'violence', 'self_harm', 'grooming', 'sexual_content']) {
        expect(
          showsHelpBlockAction(
            flaggedDirection: 'inbound',
            category: 'social_concern',
            concernTypes: [concern],
            senderIsService: true,
          ),
          isFalse,
          reason: 'service sender must never show block for $concern',
        );
        expect(
          showsHelpBlockAction(
            flaggedDirection: 'inbound',
            category: 'social_concern',
            concernTypes: [concern],
            senderIsService: false,
          ),
          isTrue,
          reason: 'non-service inbound sender keeps block for $concern',
        );
        expect(
          showsHelpBlockAction(
            flaggedDirection: 'inbound',
            category: 'social_concern',
            concernTypes: [concern],
            senderIsService: null,
          ),
          isTrue,
          reason: 'omitted senderIsService keeps existing block behavior for $concern',
        );
      }
    });

    test('coachCardForSender mirrors mayMute: hides non-critical non-protected cards for service, keeps critical and protected', () {
      for (final hidden in const ['cyberbullying', 'hate_speech', 'violence', 'unknown_type']) {
        expect(
          coachCardForSender(
            'social_concern',
            concernTypes: [hidden],
            flaggedDirection: 'inbound',
            senderIsService: true,
            severity: 'warning',
          ),
          isNull,
          reason: 'service sender must hide non-critical non-protected advice for $hidden',
        );
        expect(
          coachCardForSender(
            'social_concern',
            concernTypes: [hidden],
            flaggedDirection: 'inbound',
            senderIsService: true,
            severity: 'critical',
          ),
          isNotNull,
          reason: 'critical alert keeps advice even for a service sender ($hidden)',
        );
        expect(
          coachCardForSender(
            'social_concern',
            concernTypes: [hidden],
            flaggedDirection: 'inbound',
            senderIsService: false,
            severity: 'warning',
          ),
          isNotNull,
          reason: 'private sender keeps advice for $hidden',
        );
      }

      for (final (concern, expectedId) in const [
        ('self_harm', CoachCardId.selfHarm),
        ('grooming', CoachCardId.grooming),
        ('grooming_risk', CoachCardId.grooming),
        ('sexual_content', CoachCardId.sexualContent),
        ('explicit_content', CoachCardId.sexualContent),
      ]) {
        expect(
          coachCardForSender(
            'social_concern',
            concernTypes: [concern],
            flaggedDirection: 'inbound',
            senderIsService: true,
            severity: 'warning',
          )?.id,
          expectedId,
          reason: 'protected concern $concern must keep its coaching card even for a service',
        );
      }
    });

    test('alertSenderIsService fails safe to null when grouped events disagree', () {
      final alert = _smsAlert(contact: 'TelcoOne', concernTypes: ['hate_speech'], senderIsService: true, grouped: true);
      final svc = const SocialConcernEvent(
        id: 'ev-1',
        app: 'sms',
        contact: 'TelcoOne',
        severity: 'warning',
        preview: 'Balance low',
        senderIsService: true,
      );
      final person = const SocialConcernEvent(
        id: 'ev-2',
        app: 'sms',
        contact: 'TelcoOne',
        severity: 'warning',
        preview: 'Hello',
        senderIsService: false,
      );
      expect(alertSenderIsService(alert, svc, [svc]), isTrue);
      expect(alertSenderIsService(alert, svc, [svc, person]), isNull);
    });
  });

  group('#1575 Parent alert detail widget behavior', () {
    testWidgets('service written like a normal word loses bullying/hate-speech advice and block button, keeps vote controls',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final concern in const ['cyberbullying', 'hate_speech']) {
        final alert = _smsAlert(contact: 'TelcoOne', concernTypes: [concern], senderIsService: true, severity: 'warning');
        final api = _api(
          contact: 'TelcoOne',
          preview: 'Prepaid credit notice — synthetic false-alert fixture.',
          concernTypes: [concern],
          senderIsService: true,
        );
        await tester.pumpWidget(_detail(api: api, alert: alert));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
        expect(find.byType(CoachCardSection), findsNothing);
        expect(find.byKey(const ValueKey('p15Action-talk')), findsNothing);
        expect(find.byKey(const ValueKey('p15VoteFooter')), findsOneWidget);
        expect(find.text('If your child is being bullied online'), findsNothing);
        expect(find.text('When your child encounters hate speech'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('service with self_harm, grooming, or sexual_content keeps advice and hides only block button',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final concern in const ['self_harm', 'grooming', 'sexual_content']) {
        final alert = _smsAlert(contact: 'TelcoOne', concernTypes: [concern], senderIsService: true);
        final api = _api(
          contact: 'TelcoOne',
          preview: 'Protected concern fixture.',
          concernTypes: [concern],
          senderIsService: true,
        );
        await tester.pumpWidget(_detail(api: api, alert: alert));
        await tester.pumpAndSettle();

        expect(find.byType(CoachCardSection), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-talk')), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
        expect(find.byKey(const ValueKey('p15VoteFooter')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('critical threat from a service keeps advice and Talk tile, hides only block button (Claude 8021309838)',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final alert = _smsAlert(
        contact: 'TelcoOne',
        concernTypes: const ['violence'],
        senderIsService: true,
        severity: 'critical',
      );
      final api = _api(
        contact: 'TelcoOne',
        preview: 'Critical threat fixture from spoofed service sender.',
        concernTypes: const ['violence'],
        senderIsService: true,
        severity: 'critical',
      );
      await tester.pumpWidget(_detail(api: api, alert: alert));
      await tester.pumpAndSettle();

      expect(find.byType(CoachCardSection), findsOneWidget);
      expect(find.byKey(const ValueKey('p15Action-talk')), findsOneWidget);
      expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
      expect(find.byKey(const ValueKey('p15VoteFooter')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('contact saved in capitals and private number with company-like name keep button and advice (Ahmed row)',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final (contact, app, senderIsService) in const [
        ('DAD', 'whatsapp', null),
        ('MOBILECO', 'sms', false),
        ('PARCEL123', 'sms', false),
      ]) {
        final alert = _smsAlert(
          contact: contact,
          app: app,
          concernTypes: const ['cyberbullying'],
          senderIsService: senderIsService,
        );
        final api = _api(
          contact: contact,
          app: app,
          preview: 'Mean message fixture.',
          concernTypes: const ['cyberbullying'],
          senderIsService: senderIsService,
        );
        await tester.pumpWidget(_detail(api: api, alert: alert));
        await tester.pumpAndSettle();

        expect(find.byType(CoachCardSection), findsOneWidget, reason: '$contact must keep advice');
        expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsOneWidget, reason: '$contact must keep block button');
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('older app omitting senderIsService and uncertain sender keep warning and neutral advice', (tester) async {
      tester.view.physicalSize = const Size(390, 2800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Older SMS app omitting senderIsService -> unchanged (keeps button and bullying advice).
      final legacyAlert = _smsAlert(contact: 'CARRIERCO', concernTypes: const ['cyberbullying'], senderIsService: null);
      final legacyApi = _api(
        contact: 'CARRIERCO',
        preview: 'Legacy SMS fixture.',
        concernTypes: const ['cyberbullying'],
        senderIsService: null,
      );
      await tester.pumpWidget(_detail(api: legacyApi, alert: legacyAlert));
      await tester.pumpAndSettle();
      expect(find.byType(CoachCardSection), findsOneWidget);
      expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsOneWidget);

      // Uncertain sender (no address report, unknown direction) -> warning stays, neutral advice stays.
      final uncertainAlert = _smsAlert(
        contact: 'Operator',
        app: 'whatsapp',
        concernTypes: const ['cyberbullying'],
        senderIsService: null,
        flaggedDirection: null,
        contactUncertain: true,
      );
      final uncertainApi = _api(
        contact: 'Operator',
        app: 'whatsapp',
        preview: 'Uncertain sender fixture.',
        concernTypes: const ['cyberbullying'],
        senderIsService: null,
        flaggedDirection: null,
        contactUncertain: true,
      );
      await tester.pumpWidget(_detail(api: uncertainApi, alert: uncertainAlert));
      await tester.pumpAndSettle();
      expect(find.byType(CoachCardSection), findsOneWidget);
      expect(find.text("A hurtful message in your child's chat"), findsOneWidget);
      expect(find.text('If your child is being bullied online'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('legacy detail screen and snippet vault also hide non-protected non-critical advice for a confirmed service',
        (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final alert = _smsAlert(contact: 'TelcoOne', concernTypes: const ['hate_speech'], senderIsService: true);
      final api = _api(
        contact: 'TelcoOne',
        preview: 'Routine notice fixture.',
        concernTypes: const ['hate_speech'],
        senderIsService: true,
      );
      await tester.pumpWidget(_detail(api: api, alert: alert, p15: false));
      await tester.pumpAndSettle();
      expect(find.byType(CoachCardSection), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          theme: withFrameFonts(AppTheme.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SnippetVaultModal(
              title: 'TelcoOne',
              snippet: 'Routine notice fixture.',
              severity: 'warning',
              concernTypes: ['cyberbullying'],
              flaggedDirection: 'inbound',
              senderIsService: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CoachCardSection), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // Frames for UI/UX Bureau review (#1575): light and dark, English and Arabic, 390 px 1x & 320 px 200%.
    for (final (caseName, concern, severity, previewEn, previewAr) in const [
      (
        'service-routine',
        'cyberbullying',
        'warning',
        'Monthly credit reminder: top up before Friday to keep your bundle active.',
        'تذكير بالرصيد الشهري: اشحن قبل يوم الجمعة لاستمرار الباقة.',
      ),
      (
        'service-grooming',
        'grooming',
        'critical',
        'Keep this secret and send your private details.',
        'احتفظ بهذا سرًا وأرسل تفاصيلك الخاصة.',
      ),
    ]) {
      for (final (width, scale, height) in const [(390.0, 1.0, 1600.0), (320.0, 2.0, 3400.0)]) {
        for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
          for (final locale in const [Locale('en'), Locale('ar')]) {
            testWidgets(
              'frame $caseName ${locale.languageCode} ${themeMode.name} ${width.toInt()}px x$scale lays out cleanly',
              (tester) async {
                tester.view.physicalSize = Size(width, height);
                tester.view.devicePixelRatio = 1.0;
                addTearDown(tester.view.reset);

                final preview = locale.languageCode == 'ar' ? previewAr : previewEn;
                final alert = _smsAlert(
                  contact: 'TelcoOne',
                  concernTypes: [concern],
                  senderIsService: true,
                  severity: severity,
                );
                final api = _api(
                  contact: 'TelcoOne',
                  preview: preview,
                  concernTypes: [concern],
                  senderIsService: true,
                  severity: severity,
                );
                await tester.pumpWidget(_detail(
                  api: api,
                  alert: alert,
                  locale: locale,
                  themeMode: themeMode,
                  textScale: scale,
                ));
                await tester.pumpAndSettle();

                expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
                expect(find.byType(CoachCardSection), concern == 'grooming' ? findsOneWidget : findsNothing);
                expect(tester.takeException(), isNull);
                await maybeCaptureFrame(
                  tester,
                  'alert-1575-$caseName-${locale.languageCode}-${themeMode.name}-${width.toInt()}${scale == 2.0 ? '-200' : ''}.png',
                );
              },
            );
          }
        }
      }
    }

    // Additional UI/UX Bureau frames (Claude 8021309838): critical threat from a service (EN + AR, light, 390 px).
    for (final (locale, preview) in const [
      (Locale('en'), 'Pay the code tonight or I will come after you tomorrow.'),
      (Locale('ar'), 'أرسل الرمز الليلة وإلا سألاحقك غدًا.'),
    ]) {
      testWidgets('frame service-critical-threat ${locale.languageCode} light 390px lays out cleanly', (tester) async {
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final alert = _smsAlert(
          contact: 'TelcoOne',
          concernTypes: const ['violence'],
          senderIsService: true,
          severity: 'critical',
        );
        final api = _api(
          contact: 'TelcoOne',
          preview: preview,
          concernTypes: const ['violence'],
          senderIsService: true,
          severity: 'critical',
        );
        await tester.pumpWidget(_detail(
          api: api,
          alert: alert,
          locale: locale,
          themeMode: ThemeMode.light,
          textScale: 1.0,
        ));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
        expect(find.byType(CoachCardSection), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-talk')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(
          tester,
          'alert-1575-service-critical-threat-${locale.languageCode}-light-390.png',
        );
      });
    }
  });
}

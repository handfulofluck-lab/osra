import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart'
    show AlertTile;
import 'package:familyshield_parent/features/social/chat_identity_uncertainty.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

Future<void> _loadReviewFonts() async {
  await loadFrameFonts();
  // On Windows hosts without an engine NotoNaskhArabic checkout, load system
  // Segoe UI / Tahoma / Arial so Arabic review frames render real glyphs.
  final fallbackPaths = <String>[
    r'C:\Windows\Fonts\segoeui.ttf',
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
  ];
  final loader = FontLoader('NotoNaskhArabic');
  var loaded = false;
  for (final p in fallbackPaths) {
    final file = File(p);
    if (file.existsSync()) {
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      loaded = true;
      break;
    }
  }
  if (loaded) await loader.load();
}

Map<String, dynamic> _socialAlertJson({
  required String id,
  required String app,
  required int flaggedCount,
  String? contact = 'CreatorChannel',
  bool contactUncertain = false,
  String? contentKind,
  String? source,
  List<String>? sourceEventIds,
  bool summaryPushed = false,
}) =>
    {
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'social_concern',
      'severity': 'warning',
      'title': 'Social concern in $app',
      'body': contentKind == 'content'
          ? 'Concerning content on YouTube'
          : '$flaggedCount concerning messages on $app',
      'metadata': {
        'app': app,
        if (contact != null) 'contact': contact,
        if (contactUncertain) 'contactUncertain': true,
        if (contentKind != null) 'contentKind': contentKind,
        if (source != null) 'source': source,
        'flaggedCount': flaggedCount,
        'pushedCount': summaryPushed ? flaggedCount : 1,
        'summaryPushed': summaryPushed,
        'latestAt': '2026-12-13T04:10:00Z',
        'concernTypes': ['substance_use'],
        'bodyKey': 'alertBodySocialConcern',
        'bodyParams': {'app': app},
        if (sourceEventIds != null && sourceEventIds.isNotEmpty) ...{
          'primarySocialEventId': sourceEventIds.first,
          'latestSourceEventId': sourceEventIds.last,
          'sourceEventIds': sourceEventIds,
        },
      },
      'createdAt': '2026-12-13T04:00:00Z',
      'updatedAt': '2026-12-13T04:10:00Z',
      'lastActivityAt': '2026-12-13T04:10:00Z',
      'acknowledged': false,
      'attemptCount': flaggedCount,
    };

FakeApiClient _makeApi({
  required List<Map<String, dynamic>> alertItems,
  List<Map<String, dynamic>> socialEvents = const [],
}) =>
    FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {
              'id': 'child-1',
              'familyId': 'fam-1',
              'displayName': 'Alex',
              'birthDate': '2014-06-15',
            },
          ],
          'devices': [
            {
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Redmi Note 13',
              'status': 'online',
            },
          ],
        },
      ),
      'GET /v1/alerts': (_) => {
            'items': alertItems,
            'total': alertItems.length,
            'page': 1,
            'limit': 50,
          },
      'GET /v1/social/events': (_) => {'items': socialEvents},
    });

Widget _wrapScreen(
  Widget child, {
  required FakeApiClient api,
  Locale locale = const Locale('en'),
  double textScale = 1.0,
  bool p15Enabled = true,
}) =>
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p15AlertDetailEnabledProvider.overrideWithValue(p15Enabled),
      ],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: withFrameFonts(AppTheme.light),
          builder: (context, w) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: w!,
          ),
          home: child,
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await configureDateFormatting();
    await _loadReviewFonts();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('all 7 locales provide new content keys while retaining message keys (#1798)', () async {
    const locales = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];
    for (final code in locales) {
      final l10n = await AppLocalizations.delegate.load(Locale(code));
      final ytAlert = Alert.fromJson(_socialAlertJson(
        id: 'yt-1',
        app: 'youtube',
        flaggedCount: 1,
        contentKind: 'content',
        source: 'screen',
      ));
      final waAlert = Alert.fromJson(_socialAlertJson(
        id: 'wa-1',
        app: 'whatsapp',
        flaggedCount: 2,
        contentKind: 'message',
        source: 'screen',
      ));

      for (final n in [1, 2, 3, 11]) {
        final contentTitle = l10n.socialAlertContentCountTitle(n, 'YouTube');
        final contentPush = l10n.socialAlertMoreContentPush(n, 'Alex', 'YouTube');
        final msgTitle = l10n.socialAlertCountTitle(n, 'WhatsApp');
        final msgPush = l10n.socialAlertMorePush(n, 'Alex', 'WhatsApp');
        expect(contentTitle, contains('YouTube'), reason: '$code contentTitle($n)');
        expect(contentPush, contains('YouTube'), reason: '$code contentPush($n)');
        expect(contentPush, contains('Alex'), reason: '$code contentPush($n)');
        expect(contentTitle, isNot(equals(l10n.socialAlertCountTitle(n, 'YouTube'))),
            reason: '$code content key must be distinct from message key');
        expect(contentPush, isNot(equals(l10n.socialAlertMorePush(n, 'Alex', 'YouTube'))),
            reason: '$code content push key must be distinct from message push key');
        expect(msgTitle, contains('WhatsApp'));
        expect(msgPush, contains('WhatsApp'));
      }

      // Helper dispatch routes YouTube to content key and WhatsApp to message key.
      expect(
        l10n.socialAlertCountTitleFor(ytAlert, count: 1, appLabel: 'YouTube'),
        l10n.socialAlertContentCountTitle(1, 'YouTube'),
      );
      expect(
        l10n.socialAlertMorePushFor(ytAlert, count: 2, child: 'Alex', appLabel: 'YouTube'),
        l10n.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
      );
      expect(
        l10n.socialAlertCountTitleFor(waAlert, count: 2, appLabel: 'WhatsApp'),
        l10n.socialAlertCountTitle(2, 'WhatsApp'),
      );
      expect(
        l10n.socialAlertMorePushFor(waAlert, count: 2, child: 'Alex', appLabel: 'WhatsApp'),
        l10n.socialAlertMorePush(2, 'Alex', 'WhatsApp'),
      );
    }

    // Exact Bureau-signed strings pinned for #1798 (UI/UX 7663165948, AR 7663172708, FR 7663193685).
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    expect(en.socialAlertContentCountTitle(1, 'YouTube'), 'Concerning content on YouTube');
    expect(en.socialAlertContentCountTitle(2, 'YouTube'), 'Concerning content on YouTube');
    expect(en.socialAlertMoreContentPush(1, 'Alex', 'YouTube'),
        'More concerning content for Alex on YouTube');
    expect(en.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
        'More concerning content for Alex on YouTube (2)');
    expect(en.socialAlertCountTitle(1, 'WhatsApp'), '1 concerning message on WhatsApp');
    expect(en.socialAlertCountTitle(2, 'WhatsApp'), '2 concerning messages on WhatsApp');

    final ar = await AppLocalizations.delegate.load(const Locale('ar'));
    expect(ar.socialAlertContentCountTitle(1, 'YouTube'), 'محتوى يستدعي المراجعة في YouTube');
    expect(ar.socialAlertContentCountTitle(2, 'YouTube'), 'محتوى يستدعي المراجعة في YouTube');
    expect(ar.socialAlertMoreContentPush(1, 'Alex', 'YouTube'),
        'محتوى آخر يستدعي المراجعة لدى Alex في YouTube');
    expect(ar.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
        'محتوى آخر يستدعي المراجعة لدى Alex في YouTube (2)');
    expect(ar.socialAlertLatestContentAt('08:10'), 'آخر محتوى 08:10');

    final fr = await AppLocalizations.delegate.load(const Locale('fr'));
    expect(fr.socialAlertContentCountTitle(2, 'YouTube'), 'Contenu préoccupant sur YouTube');
    expect(fr.socialAlertMoreContentPush(1, 'Alex', 'YouTube'),
        'Un autre contenu préoccupant pour Alex sur YouTube');
    expect(fr.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
        'Autres contenus préoccupants pour Alex sur YouTube (2)');

    final tr = await AppLocalizations.delegate.load(const Locale('tr'));
    expect(tr.socialAlertContentCountTitle(2, 'YouTube'), 'YouTube uygulamasında endişe verici içerik');
    expect(tr.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
        'Alex için YouTube uygulamasında daha fazla endişe verici içerik (2)');

    final ur = await AppLocalizations.delegate.load(const Locale('ur'));
    expect(ur.socialAlertContentCountTitle(2, 'YouTube'), 'YouTube پر تشویشناک مواد');
    expect(ur.socialAlertMoreContentPush(2, 'Alex', 'YouTube'),
        'YouTube پر Alex کے لیے مزید تشویشناک مواد (2)');
    expect(ur.socialContextFlaggedContentLabel, 'نشان زدہ مواد');
  });

  test('legacy alerts missing source metadata and lock-screen push stay accurate (#1798)', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));

    // Legacy YouTube alert with NO source and NO contentKind -> still content.
    final legacyYt = Alert.fromJson(_socialAlertJson(
      id: 'legacy-yt',
      app: 'youtube',
      flaggedCount: 2,
      contact: '',
    ));
    expect(legacyYt.isContentSocialAlert, isTrue);
    expect(
      en.socialAlertCountTitleFor(legacyYt, count: 2, appLabel: 'YouTube'),
      'Concerning content on YouTube',
    );

    // Legacy WhatsApp alert with NO source and NO contentKind -> retains messages.
    final legacyWa = Alert.fromJson(_socialAlertJson(
      id: 'legacy-wa',
      app: 'whatsapp',
      flaggedCount: 2,
      contact: 'Samira',
    ));
    expect(legacyWa.isContentSocialAlert, isFalse);
    expect(
      en.socialAlertCountTitleFor(legacyWa, count: 2, appLabel: 'WhatsApp'),
      '2 concerning messages on WhatsApp',
    );

    // Legacy social alert with missing app & source metadata -> neutral fallback, no "messages".
    final legacyUnknown = Alert.fromJson({
      'id': 'legacy-unknown',
      'childId': 'child-1',
      'category': 'social_concern',
      'severity': 'warning',
      'title': 'Social concern',
      'body': '',
      'metadata': const <String, dynamic>{},
      'createdAt': '2026-12-13T04:00:00Z',
      'acknowledged': false,
    });
    expect(legacyUnknown.hasSocialCountSummary, isFalse);
    expect(
      en.alertTitleFor(legacyUnknown.category, legacyUnknown.title, isEnglish: true),
      'Social safety alert',
    );

    // Initial push & summary push notifications keep lock-screen safety and never say "concerning messages".
    final initialYt = Alert.fromJson(_socialAlertJson(
      id: 'yt-push-1',
      app: 'youtube',
      flaggedCount: 1,
      contentKind: 'content',
      source: 'screen',
      summaryPushed: false,
    ));
    final summaryYt = Alert.fromJson(_socialAlertJson(
      id: 'yt-push-1',
      app: 'youtube',
      flaggedCount: 2,
      contentKind: 'content',
      source: 'screen',
      summaryPushed: true,
    ));
    for (final a in [initialYt, summaryYt]) {
      final visible = VisibleAlert.from(a, l10n: en, isEnglish: true);
      expect(visible.title.toLowerCase(), isNot(contains('message')));
      expect(visible.body.toLowerCase(), isNot(contains('message')));
      expect(visible.body, en.alertPushBodyGeneric);
    }
  });

  testWidgets(
      'Alert list (P-14), both detail routes (P-15 & classic), and child-card AlertTile render content for YouTube and messages for WhatsApp (#1798)',
      (tester) async {
    final ytSingle = _socialAlertJson(
      id: 'yt-single',
      app: 'youtube',
      flaggedCount: 1,
      contact: '',
      contentKind: 'content',
      source: 'screen',
      sourceEventIds: ['ev-yt-1'],
    );
    final ytTwo = _socialAlertJson(
      id: 'yt-two',
      app: 'youtube',
      flaggedCount: 2,
      contact: 'CreatorChannel',
      contentKind: 'content',
      source: 'screen',
      sourceEventIds: ['ev-yt-1', 'ev-yt-2'],
      summaryPushed: true,
    );
    final waTwo = _socialAlertJson(
      id: 'wa-two',
      app: 'whatsapp',
      flaggedCount: 2,
      contact: 'Samira',
      contentKind: 'message',
      source: 'screen',
      sourceEventIds: ['ev-wa-1', 'ev-wa-2'],
    );

    final socialEvents = [
      {
        'id': 'ev-yt-1',
        'childId': 'child-1',
        'app': 'youtube',
        'contact': 'CreatorChannel',
        'preview': 'Synthetic flagged video title 1',
        'severity': 'warning',
        'createdAt': '2026-12-13T04:00:00Z',
      },
      {
        'id': 'ev-yt-2',
        'childId': 'child-1',
        'app': 'youtube',
        'contact': 'CreatorChannel',
        'preview': 'Synthetic flagged video title 2',
        'severity': 'warning',
        'createdAt': '2026-12-13T04:05:00Z',
      },
    ];

    final api = _makeApi(
      alertItems: [ytSingle, ytTwo, waTwo],
      socialEvents: socialEvents,
    );

    // 1. Alert list (P-14)
    await tester.pumpWidget(_wrapScreen(
      const AlertsP14Screen(),
      api: api,
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Concerning content on'), findsNWidgets(2));
    expect(find.textContaining('2 concerning messages on'), findsOneWidget);

    // 2. P-15 detail route (2 YouTube videos in one window -> header + grouped accordion say content, no "Chat with")
    await tester.pumpWidget(_wrapScreen(
      AlertDetailScreen(
        alertId: 'yt-two',
        initialAlert: Alert.fromJson(ytTwo),
      ),
      api: api,
      p15Enabled: true,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsNWidgets(2));
    expect(find.text('Flagged content'), findsNWidgets(2));
    expect(find.textContaining('Flagged message'), findsNothing);
    expect(find.textContaining('concerning message'), findsNothing);
    expect(find.textContaining('Chat with'), findsNothing);
    expect(find.text(firstStrongIsolate('CreatorChannel')), findsOneWidget);

    // 2b. P-15 detail route with unnamed YouTube video -> omits "Chat with an unknown contact".
    await tester.pumpWidget(_wrapScreen(
      AlertDetailScreen(
        alertId: 'yt-single',
        initialAlert: Alert.fromJson(ytSingle),
      ),
      api: api,
      p15Enabled: true,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsOneWidget);
    expect(find.textContaining('Chat with'), findsNothing);
    expect(find.textContaining('unknown contact'), findsNothing);

    // 3. Classic AlertDetailScreen route
    await tester.pumpWidget(_wrapScreen(
      AlertDetailScreen(
        alertId: 'yt-two',
        initialAlert: Alert.fromJson(ytTwo),
      ),
      api: api,
      p15Enabled: false,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsOneWidget);
    expect(find.textContaining('concerning message'), findsNothing);
    expect(find.textContaining('Chat with'), findsNothing);

    // 4. Child-card preview (AlertTile) for YouTube (1 & 2) + WhatsApp (2) + Legacy YouTube
    final legacyYt = _socialAlertJson(
      id: 'yt-legacy',
      app: 'youtube',
      flaggedCount: 1,
      contact: '',
    );
    await tester.pumpWidget(_wrapScreen(
      Scaffold(
        body: ListView(
          children: [
            AlertTile(alert: Alert.fromJson(ytSingle)),
            AlertTile(alert: Alert.fromJson(ytTwo)),
            AlertTile(alert: Alert.fromJson(waTwo)),
            AlertTile(alert: Alert.fromJson(legacyYt)),
          ],
        ),
      ),
      api: api,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsNWidgets(3));
    expect(find.text('2 concerning messages on ${ltrIsolate('WhatsApp')}'), findsOneWidget);
    expect(find.text('Chat with ${firstStrongIsolate('Samira')}'), findsOneWidget);
    expect(find.textContaining('unknown contact'), findsNothing);
  });

  testWidgets(
      'ChatIdentityUncertaintyMarker is gated to chat alerts on both detail routes and AlertTile (#1798 Codex review)',
      (tester) async {
    // Mutant: rendering ChatIdentityUncertaintyMarker for content alerts with contactUncertain=true
    // exposes chat-specific help on YouTube video alerts.
    final ytUncertainNoChannel = _socialAlertJson(
      id: 'yt-uncertain',
      app: 'youtube',
      flaggedCount: 1,
      contact: '',
      contactUncertain: true,
      contentKind: 'content',
      source: 'screen',
      sourceEventIds: ['ev-yt-u'],
    );
    final waUncertain = _socialAlertJson(
      id: 'wa-uncertain',
      app: 'whatsapp',
      flaggedCount: 1,
      contact: 'Samira',
      contactUncertain: true,
      contentKind: 'message',
      source: 'screen',
      sourceEventIds: ['ev-wa-u'],
    );
    final api = _makeApi(
      alertItems: [ytUncertainNoChannel, waUncertain],
      socialEvents: [
        {
          'id': 'ev-yt-u',
          'childId': 'child-1',
          'app': 'youtube',
          'contact': '',
          'contactUncertain': true,
          'preview': 'Synthetic flagged video title',
          'severity': 'warning',
          'createdAt': '2026-12-13T04:00:00Z',
        },
        {
          'id': 'ev-wa-u',
          'childId': 'child-1',
          'app': 'whatsapp',
          'contact': 'Samira',
          'contactUncertain': true,
          'preview': 'Synthetic flagged chat text',
          'severity': 'warning',
          'createdAt': '2026-12-13T04:00:00Z',
        },
      ],
    );

    // Content alert with contactUncertain=true and absent channel -> NO marker on P-15, classic, or AlertTile.
    for (final p15 in [true, false]) {
      await tester.pumpWidget(_wrapScreen(
        AlertDetailScreen(
          alertId: 'yt-uncertain',
          initialAlert: Alert.fromJson(ytUncertainNoChannel),
        ),
        api: api,
        p15Enabled: p15,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsOneWidget);
      expect(find.byType(ChatIdentityUncertaintyMarker), findsNothing,
          reason: 'content alert must not show chat uncertainty marker (p15=$p15)');
      expect(find.textContaining('Chat with'), findsNothing);
    }

    await tester.pumpWidget(_wrapScreen(
      Scaffold(
        body: ListView(
          children: [AlertTile(alert: Alert.fromJson(ytUncertainNoChannel))],
        ),
      ),
      api: api,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Concerning content on ${ltrIsolate('YouTube')}'), findsOneWidget);
    expect(find.byType(ChatIdentityUncertaintyMarker), findsNothing);

    // Chat control with contactUncertain=true -> KEEPS marker on both detail routes.
    for (final p15 in [true, false]) {
      await tester.pumpWidget(_wrapScreen(
        AlertDetailScreen(
          alertId: 'wa-uncertain',
          initialAlert: Alert.fromJson(waUncertain),
        ),
        api: api,
        p15Enabled: p15,
      ));
      await tester.pumpAndSettle();
      expect(find.text('1 concerning message on ${ltrIsolate('WhatsApp')}'), findsOneWidget);
      expect(find.byType(ChatIdentityUncertaintyMarker), findsOneWidget,
          reason: 'chat alert must retain chat uncertainty marker (p15=$p15)');
    }
  });

  group('EN + AR review frames at 320 dp and 200% text (#1798)', () {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      final tag = locale.languageCode;

      testWidgets('alert list ($tag, 320 dp, 200%) renders without overflow', (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final ytOne = _socialAlertJson(
          id: 'yt-frame-1',
          app: 'youtube',
          flaggedCount: 1,
          contact: '',
          contentKind: 'content',
          source: 'screen',
          sourceEventIds: ['ev-yt-1'],
        );
        final ytTwo = _socialAlertJson(
          id: 'yt-frame-2',
          app: 'youtube',
          flaggedCount: 2,
          contact: 'CreatorChannel',
          contentKind: 'content',
          source: 'screen',
          sourceEventIds: ['ev-yt-1', 'ev-yt-2'],
          summaryPushed: true,
        );
        final waTwo = _socialAlertJson(
          id: 'wa-frame-1',
          app: 'whatsapp',
          flaggedCount: 2,
          contact: 'Samira',
          contentKind: 'message',
          source: 'screen',
        );

        final api = _makeApi(alertItems: [ytTwo, ytOne, waTwo]);
        await tester.pumpWidget(_wrapScreen(
          const AlertsP14Screen(),
          api: api,
          locale: locale,
          textScale: 2.0,
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '1798_alert_list_${tag}_320_200.png');
      });

      testWidgets('alert detail ($tag, 320 dp, 200%) renders without overflow', (tester) async {
        tester.view.physicalSize = const Size(320, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final ytTwo = _socialAlertJson(
          id: 'yt-detail-frame',
          app: 'youtube',
          flaggedCount: 2,
          contact: 'CreatorChannel',
          contentKind: 'content',
          source: 'screen',
          sourceEventIds: ['ev-yt-1', 'ev-yt-2'],
          summaryPushed: true,
        );
        final api = _makeApi(
          alertItems: [ytTwo],
          socialEvents: [
            {
              'id': 'ev-yt-1',
              'childId': 'child-1',
              'app': 'youtube',
              'contact': 'CreatorChannel',
              'preview': 'Synthetic fixture video title 1',
              'severity': 'warning',
              'createdAt': '2026-12-13T04:00:00Z',
            },
            {
              'id': 'ev-yt-2',
              'childId': 'child-1',
              'app': 'youtube',
              'contact': 'CreatorChannel',
              'preview': 'Synthetic fixture video title 2',
              'severity': 'warning',
              'createdAt': '2026-12-13T04:05:00Z',
            },
          ],
        );

        await tester.pumpWidget(_wrapScreen(
          AlertDetailScreen(
            alertId: 'yt-detail-frame',
            initialAlert: Alert.fromJson(ytTwo),
          ),
          api: api,
          locale: locale,
          textScale: 2.0,
          p15Enabled: true,
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (tag == 'ar') {
          expect(find.textContaining('آخر رسالة'), findsNothing);
          expect(find.textContaining('الرسالة التي أثارت التنبيه'), findsNothing);
          expect(find.textContaining('آخر محتوى'), findsOneWidget);
        }
        await maybeCaptureFrame(tester, '1798_alert_detail_${tag}_320_200.png');
      });
    }
  });
}

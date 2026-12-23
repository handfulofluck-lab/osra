import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alert_safety_notes.dart';
import 'package:familyshield_parent/features/coach/local_help_numbers.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1375 (Schedule 6.1 and 6.2): every message alert states its limits, and an urgent one shows the emergency line
/// without opening anything. Both the current screen and P-15. Frames: EN and AR, 320 px, 200% text.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  // The server names the same four in `urgent-concerns-1375.test.ts`. Change both together.
  test('urgent means immediate-danger concerns or critical severity', () {
    for (final concern in ['self_harm', 'grooming', 'grooming_risk', 'violence', ' Self_Harm ']) {
      expect(isUrgentAlert('warning', 'social_concern', [concern]), isTrue, reason: concern);
    }
    expect(isUrgentAlert('critical', 'social_concern', const []), isTrue);
    expect(isUrgentAlert('warning', 'social_concern', const ['cyberbullying']), isFalse);
    expect(isUrgentAlert('info', 'social_concern', const []), isFalse);
  });

  // Mutant: take the last loaded message instead of the named one and this fails. The screens' loaders already leave
  // out messages the alert does not name, so only this row can show it.
  test('only the message the alert names as its latest counts', () {
    Alert alert(Map<String, dynamic> metadata) => Alert(
        id: 'alert-1', childId: 'child-1', severity: 'warning', category: 'social_concern', title: '', body: '', metadata: metadata);
    final events = [
      SocialConcernEvent.fromJson(const {'id': 'evt-1', 'severity': 'warning', 'concernTypes': ['drugs']}),
      SocialConcernEvent.fromJson(const {'id': 'evt-9', 'severity': 'warning', 'concernTypes': ['self_harm']}),
    ];
    final named = alert(const {'sourceEventIds': ['evt-9', 'evt-1'], 'latestSourceEventId': 'evt-1'});
    expect(latestMessageConcerns(named, events), ['drugs']);
    expect(latestMessageConcerns(alert(const {'latestSourceEventId': 'evt-2'}), events), isEmpty);
    expect(latestMessageConcerns(alert(const {}), events), isEmpty);
    expect(latestMessageConcerns(named, null), isEmpty);
  });

  Future<void> pumpAlert(WidgetTester tester,
      {required bool p15,
      required Locale locale,
      required List<String> alertConcerns,
      List<Map<String, dynamic>> events = const []}) async {
    tester.view.physicalSize = const Size(320, 3200);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(FakeApiClient({
          ...standardRoutes(),
          'GET /v1/social/events': (_) => {
                'items': events,
              },
        })),
        p15AlertDetailEnabledProvider.overrideWithValue(p15),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: AlertDetailScreen(
          alertId: 'alert-1',
          initialAlert: Alert(
            id: 'alert-1',
            childId: 'child-1',
            severity: 'warning',
            category: 'social_concern',
            title: 'Concerning message',
            body: 'Synthetic',
            createdAt: DateTime.utc(2026, 12, 23, 9),
            metadata: {
              'app': 'whatsapp',
              'contact': 'Jay',
              'concernTypes': alertConcerns,
              'latestSourceEventId': 'evt-1',
            },
          ),
          nowProvider: () => DateTime.utc(2026, 12, 23, 10),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> event(String id, List<String> concerns) => {
        'id': id,
        'childId': 'child-1',
        'app': 'whatsapp',
        'contact': 'Jay',
        'severity': 'warning',
        'concernTypes': concerns,
        'preview': 'Synthetic excerpt',
        'createdAt': '2026-12-23T09:00:00Z',
      };

  for (final p15 in [false, true]) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final (concern, excerpt) in [('self_harm', true), ('self_harm', false), ('cyberbullying', false)]) {
        final name =
            '${p15 ? 'p15' : 'current'}-$concern-${excerpt ? 'excerpt' : 'gone'}-${locale.languageCode}';
        testWidgets('#1375 $name', (tester) async {
          await pumpAlert(tester,
              p15: p15, locale: locale, alertConcerns: [concern], events: [if (excerpt) event('evt-1', [concern])]);

          final l10n = lookupAppLocalizations(locale);
          expect(find.text(l10n.p15CanBeWrong), findsOneWidget);
          // The excerpt sentence is hidden once the preview is gone (UI/UX Bureau, 23 Dec).
          expect(find.text(l10n.alertExcerptLimit), excerpt ? findsOneWidget : findsNothing);
          expect(find.textContaining('Synthetic excerpt', findRichText: true),
              excerpt && p15 ? findsWidgets : findsNothing);
          final numbers = resolveHelpNumbers(countryCode: deviceCountryCode());
          final help = find.descendant(
            of: find.byKey(const ValueKey('alertUrgentHelp')),
            matching: find.text(l10n.coachSelfHarmTip4(numbers.emergencyClauseFor(l10n))),
          );
          expect(find.byKey(const ValueKey('alertUrgentHelp')),
              concern == 'self_harm' ? findsOneWidget : findsNothing);
          if (concern == 'self_harm') expect(help, findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, '1375-$name-320-200.png');
        });
      }
    }
  }

  // Five concerns fill the alert's list, so the latest message can be urgent while the list is not (stored alerts).
  const fullList = ['cyberbullying', 'drugs', 'profanity', 'sexual_content', 'hate_speech'];
  for (final p15 in [false, true]) {
    final screen = p15 ? 'p15' : 'current';
    // Mutant: read only the alert's own list and all 14 rows fail.
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('#1375 $screen full list, urgent latest message, ${locale.languageCode}', (tester) async {
        await pumpAlert(tester,
            p15: p15, locale: locale, alertConcerns: fullList, events: [event('evt-1', ['grooming_risk'])]);
        expect(find.byKey(const ValueKey('alertUrgentHelp')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, '1375-$screen-full-list-urgent-${locale.languageCode}-320-200.png');
      });
    }

    for (final (name, concerns, events, urgent) in [
      ('no urgent concern', fullList, [event('evt-1', ['drugs'])], false),
      ('an urgent message the alert does not name', fullList, [event('evt-1', ['drugs']), event('evt-9', ['self_harm'])], false),
      ('the preview is gone', fullList, <Map<String, dynamic>>[], false),
      ('the preview is gone, urgent concern kept by the server', ['grooming_risk', ...fullList.take(4)], <Map<String, dynamic>>[], true),
      ('two urgent concerns', ['violence', 'self_harm', ...fullList.take(3)], <Map<String, dynamic>>[], true),
    ]) {
      testWidgets('#1375 $screen full list: $name', (tester) async {
        await pumpAlert(tester, p15: p15, locale: const Locale('en'), alertConcerns: concerns, events: events);
        expect(find.byKey(const ValueKey('alertUrgentHelp')), urgent ? findsOneWidget : findsNothing);
      });
    }
  }
}

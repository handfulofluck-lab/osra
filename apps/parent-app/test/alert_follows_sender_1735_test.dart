import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/coach/coach_content.dart';
import 'package:familyshield_parent/features/social/social_context_thread.dart';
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

/// #1735 (Parent part of #1708): the child's own lines were shown as "From {contact}" with the
/// victim's coaching card and "Help {child} block {contact}". Header, bubble, card and block action
/// now follow who wrote the flagged line: inbound, outbound, or not known (never read as inbound).
///
/// Mutants:
/// - `socialContactHeaderLine` returning `socialAlertFromContactOnly` for every direction: the header rows fail.
/// - `_forDirection` returning the card unchanged: the card rows fail.
/// - `showsHelpBlockAction` returning true: the outbound and unknown tile rows fail; returning
///   `direction == inbound` only: the grooming row fails.
/// - the unknown bubble keeping the 85 % start-aligned box: the full-width rows fail.
const _directions = <String?>['inbound', 'outbound', null];

Alert _alert({List<String> concernTypes = const ['cyberbullying']}) => Alert(
      id: 'alert-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'high',
      category: 'social_concern',
      title: 'Concerning message',
      body: '',
      createdAt: DateTime.utc(2026, 12, 12, 9, 42),
      metadata: {
        'app': 'whatsapp',
        'contact': 'Jay',
        'concernTypes': concernTypes,
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-1',
        'socialMessageCount': 1,
      },
    );

FakeApiClient _api(String? direction) => FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthYear': 2014},
          ],
          'devices': [
            {
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'android',
              'model': 'Galaxy S23',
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
                'app': 'whatsapp',
                'contact': 'Jay',
                'preview': 'Nobody likes you',
                'createdAt': '2026-12-12T09:42:00Z',
                if (direction != null) 'flaggedDirection': direction,
                'contextBefore': [
                  {'text': 'Are you coming tomorrow?', 'direction': 'inbound'},
                  {'text': 'Maybe', 'direction': 'outbound'},
                ],
                'contextAfter': [
                  {'text': 'Stop it', 'direction': 'unknown'},
                ],
              },
            ],
          },
    });

Widget _detail({
  required FakeApiClient api,
  Alert? alert,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
  bool p15 = true,
}) {
  final router = GoRouter(
    initialLocation: '/alerts/alert-1',
    routes: [
      GoRoute(
        path: '/alerts/:id',
        builder: (_, s) => AlertDetailScreen(
          alertId: s.pathParameters['id']!,
          initialAlert: alert ?? _alert(),
          nowProvider: () => DateTime.utc(2026, 12, 12, 10, 0),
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

Widget _thread({
  required String? direction,
  double width = 390,
  double textScale = 1.0,
  Locale locale = const Locale('en'),
}) =>
    MaterialApp(
      locale: locale,
      theme: withFrameFonts(AppTheme.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 900), textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: SocialContextThread(
                flaggedText: 'Nobody likes you',
                severity: 'warning',
                flaggedDirection: direction,
                before: const [
                  SocialContextLine(text: 'Line one', direction: 'inbound'),
                  SocialContextLine(text: 'Line two', direction: 'outbound'),
                  SocialContextLine(text: 'Line three', direction: 'unknown'),
                ],
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  group('#1735 direction rules', () {
    test('only inbound and outbound are directions; everything else is not known', () {
      expect(normalizeFlaggedDirection('inbound'), 'inbound');
      expect(normalizeFlaggedDirection(' Outbound '), 'outbound');
      for (final raw in <Object?>[null, '', 'unknown', 'received', 'sent', 1, true]) {
        expect(normalizeFlaggedDirection(raw), isNull, reason: '$raw');
      }
    });

    test('the API field parses to inbound, outbound or null, and an old row with none is null', () {
      SocialConcernEvent parse(Object? value) => SocialConcernEvent.fromJson({
            'id': 'e',
            'app': 'whatsapp',
            'contact': 'Jay',
            'preview': 'x',
            if (value != null) 'flaggedDirection': value,
          });
      expect(parse('inbound').flaggedDirection, 'inbound');
      expect(parse('outbound').flaggedDirection, 'outbound');
      expect(parse(null).flaggedDirection, isNull);
      expect(parse('unknown').flaggedDirection, isNull);
    });

    test('an alert follows its loaded message first, then what the alert itself carries', () {
      final event = SocialConcernEvent.fromJson(
          {'id': 'e', 'app': 'whatsapp', 'contact': 'Jay', 'preview': 'x', 'flaggedDirection': 'outbound'});
      final plain = _alert();
      expect(alertFlaggedDirection(plain), isNull);
      expect(alertFlaggedDirection(plain, event), 'outbound');
      final carrying = Alert(
        id: 'a',
        childId: 'c',
        severity: 'high',
        category: 'social_concern',
        title: '',
        body: '',
        metadata: const {'flaggedDirection': 'inbound'},
      );
      expect(alertFlaggedDirection(carrying), 'inbound');
      expect(alertFlaggedDirection(carrying, event), 'outbound');
    });

    test('the header says From only for inbound, in all 7 languages', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        expect(socialContactHeaderLine(l10n, 'inbound', 'Jay'), l10n.socialAlertFromContactOnly('Jay'));
        expect(socialContactHeaderLine(l10n, 'outbound', 'Jay'), l10n.socialAlertSentToContact('Jay'));
        for (final unknown in <String?>[null, 'unknown', '']) {
          expect(socialContactHeaderLine(l10n, unknown, 'Jay'), l10n.socialAlertChatWithContact('Jay'));
        }
        expect(l10n.socialAlertSentToContact('Jay'), contains('Jay'));
        expect(l10n.socialAlertChatWithContact('Jay'), contains('Jay'));
        expect(l10n.socialAlertSentToContact('Jay'), isNot(l10n.socialAlertFromContactOnly('Jay')),
            reason: '${locale.languageCode}: a sent line must not read like a received one');
        expect(l10n.socialContextDirectionUnknown, isNotEmpty);
      }
      final en = lookupAppLocalizations(const Locale('en'));
      expect(en.socialAlertSentToContact('Jay'), 'Sent to Jay');
      expect(en.socialAlertChatWithContact('Jay'), 'Chat with Jay');
      expect(en.socialContextDirectionUnknown, 'Sender not confirmed');
    });

    test('the cyberbullying card follows the direction; every other card is the same for all three', () {
      for (final lookup in <CoachCard Function(String?)>[
        (d) => coachCardFor('cyberbullying', const [], d),
        (d) => coachCardFor('social_concern', const ['cyberbullying'], d),
        (d) => coachCardForAlert('social_concern', const ['cyberbullying'], d)!,
      ]) {
        expect(lookup('inbound').title, 'If your child is being bullied online');
        expect(lookup('outbound').title, 'If your child sent a hurtful message');
        expect(lookup(null).title, "A hurtful message in your child's chat");
        expect(lookup('unknown').title, "A hurtful message in your child's chat");
        expect(lookup('outbound').titleAr, 'إذا أرسل طفلك رسالة جارحة');
        expect(lookup(null).titleAr, 'رسالة جارحة في محادثة طفلك');
        for (final d in _directions) {
          expect(lookup(d).tips, hasLength(5));
          expect(lookup(d).tipsAr, hasLength(5));
        }
      }
      for (final category in ['grooming', 'self_harm', 'sexual_content', 'violence', 'hate_speech', 'screen_time']) {
        final cards = {for (final d in _directions) coachCardFor(category, const [], d).title};
        expect(cards, hasLength(1), reason: category);
      }
      final grooming = {for (final d in _directions) coachCardFor('social_concern', const ['grooming'], d).title};
      expect(grooming, hasLength(1));
    });

    test('Help block shows for an inbound line, and always for grooming', () {
      bool shows(String? d, {String category = 'social_concern', List<String> types = const ['cyberbullying']}) =>
          showsHelpBlockAction(flaggedDirection: d, category: category, concernTypes: types);
      expect(shows('inbound'), isTrue);
      expect(shows('outbound'), isFalse);
      expect(shows(null), isFalse);
      expect(shows('unknown'), isFalse);
      for (final d in _directions) {
        expect(shows(d, types: const ['grooming']), isTrue, reason: '$d');
        expect(shows(d, types: const ['grooming_risk']), isTrue, reason: '$d');
        expect(shows(d, category: 'grooming', types: const []), isTrue, reason: '$d');
      }
    });
  });

  group('#1735 flagged bubble and context lines', () {
    for (final (width, scale) in const [(390.0, 1.0), (320.0, 2.0)]) {
      testWidgets('each direction sits on its own side at ${width.toInt()} px, text x$scale', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        for (final locale in const [Locale('en'), Locale('ar')]) {
          final l10n = lookupAppLocalizations(locale);
          final rtl = locale.languageCode == 'ar';
          final flagged = find.byKey(const ValueKey('socialContextFlagged'));

          // Outbound: end side, "Sent".
          await tester.pumpWidget(_thread(direction: 'outbound', width: width, textScale: scale, locale: locale));
          await tester.pumpAndSettle();
          expect(find.text('${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionOutbound}'), findsOneWidget);
          var box = tester.getRect(flagged);
          expect(box.width, lessThanOrEqualTo(width * 0.85 + 0.01));
          expect(rtl ? box.left : width - box.right, moreOrLessEquals(0, epsilon: 0.01));

          // Inbound: start side, "Received".
          await tester.pumpWidget(_thread(direction: 'inbound', width: width, textScale: scale, locale: locale));
          await tester.pumpAndSettle();
          expect(find.text('${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionInbound}'), findsOneWidget);
          box = tester.getRect(flagged);
          expect(box.width, lessThanOrEqualTo(width * 0.85 + 0.01));
          expect(rtl ? width - box.right : box.left, moreOrLessEquals(0, epsilon: 0.01));

          // Not known: neither side, the whole row, "Sender not confirmed".
          for (final unknown in <String?>[null, 'unknown']) {
            await tester.pumpWidget(_thread(direction: unknown, width: width, textScale: scale, locale: locale));
            await tester.pumpAndSettle();
            expect(find.text('${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionUnknown}'), findsOneWidget);
            box = tester.getRect(flagged);
            expect(box.left, moreOrLessEquals(0, epsilon: 0.01));
            expect(box.right, moreOrLessEquals(width, epsilon: 0.01));
            expect(find.textContaining(l10n.socialContextDirectionInbound), findsOneWidget,
                reason: 'only the received context line says Received');
          }

          // Context lines: received at the start, sent at the end, not known across the row with its label.
          final received = tester.getRect(find.byKey(const ValueKey('socialContextBefore-0')));
          final sent = tester.getRect(find.byKey(const ValueKey('socialContextBefore-1')));
          final unconfirmed = tester.getRect(find.byKey(const ValueKey('socialContextBefore-2')));
          expect(rtl ? width - received.right : received.left, moreOrLessEquals(0, epsilon: 0.01));
          expect(rtl ? sent.left : width - sent.right, moreOrLessEquals(0, epsilon: 0.01));
          expect(unconfirmed.left, moreOrLessEquals(0, epsilon: 0.01));
          expect(unconfirmed.right, moreOrLessEquals(width, epsilon: 0.01));
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('socialContextBefore-2')),
              matching: find.text(l10n.socialContextDirectionUnknown),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  });

  group('#1735 alert detail follows the direction', () {
    for (final direction in _directions) {
      final name = direction ?? 'unknown';
      testWidgets('$name: header, card and block action', (tester) async {
        tester.view.physicalSize = const Size(390, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_detail(api: _api(direction)));
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(const Locale('en'));
        final sender = tester.widget<Text>(find.byKey(const ValueKey('p15Sender'))).data!;

        switch (direction) {
          case 'inbound':
            expect(sender, startsWith('From '));
            expect(find.text('If your child is being bullied online'), findsOneWidget);
            expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsOneWidget);
          case 'outbound':
            expect(sender, startsWith('Sent to '));
            expect(find.text('If your child sent a hurtful message'), findsOneWidget);
            expect(find.text('If your child is being bullied online'), findsNothing);
            expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
          default:
            expect(sender, startsWith('Chat with '));
            expect(find.text("A hurtful message in your child's chat"), findsOneWidget);
            expect(find.text('If your child is being bullied online'), findsNothing);
            expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
            expect(find.text('${l10n.socialContextFlaggedLabel} · ${l10n.socialContextDirectionUnknown}'),
                findsOneWidget);
        }
        expect(sender, contains('Jay'));
        // Nothing is dropped: the flagged line and the other actions are there for every direction.
        expect(find.text('Nobody likes you'), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-talk')), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-limits')), findsOneWidget);
        expect(find.byKey(const ValueKey('p15Action-apps')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name: a grooming alert keeps the block action', (tester) async {
        tester.view.physicalSize = const Size(390, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_detail(api: _api(direction), alert: _alert(concernTypes: const ['grooming'])));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name: the older alert detail uses the same header and card', (tester) async {
        tester.view.physicalSize = const Size(390, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_detail(api: _api(direction), p15: false));
        await tester.pumpAndSettle();
        final sender = tester.widget<Text>(find.byKey(const ValueKey('alertDetailCountSub'))).data!;
        expect(
          sender,
          startsWith(switch (direction) { 'inbound' => 'From ', 'outbound' => 'Sent to ', _ => 'Chat with ' }),
        );
        expect(
          find.text(switch (direction) {
            'inbound' => 'If your child is being bullied online',
            'outbound' => 'If your child sent a hurtful message',
            _ => "A hurtful message in your child's chat",
          }),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    // Frames for the Bureaus: 390 and 320 with text at 200 %, light and dark, English and Arabic.
    for (final (width, scale, height) in const [(390.0, 1.0, 2300.0), (320.0, 2.0, 5200.0)]) {
      for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final locale in const [Locale('en'), Locale('ar')]) {
          for (final direction in _directions) {
            final name = direction ?? 'unknown';
            testWidgets(
                'frame $name ${locale.languageCode} ${themeMode.name} ${width.toInt()} px x$scale lays out with no overflow',
                (tester) async {
              tester.view.physicalSize = Size(width, height);
              tester.view.devicePixelRatio = 1.0;
              addTearDown(tester.view.reset);
              await tester.pumpWidget(_detail(
                api: _api(direction),
                locale: locale,
                themeMode: themeMode,
                textScale: scale,
              ));
              await tester.pumpAndSettle();
              expect(find.byKey(const ValueKey('p15Sender')), findsOneWidget);
              expect(tester.takeException(), isNull);
              await maybeCaptureFrame(
                tester,
                'alert-1735-$name-${locale.languageCode}-${themeMode.name}-${width.toInt()}${scale == 2.0 ? '-200' : ''}.png',
              );
            });
          }
        }
      }
    }
  });
}

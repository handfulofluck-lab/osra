import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/content/snippet_vault_modal.dart';
import 'package:familyshield_parent/features/social/social_context_thread.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/social_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';

import 'frame_capture.dart';

Widget _harness({
  required Widget child,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double width = 390,
  double textScale = 1.0,
  bool scroll = true,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      locale: locale,
      theme: withFrameFonts(AppTheme.light),
      darkTheme: withFrameFonts(AppTheme.dark),
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 900),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: scroll ? SingleChildScrollView(child: child) : child,
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  group('#1305 item 7 — SocialConcernEvent context model', () {
    // Mutant: dropping contextBefore/contextAfter/flaggedDirection parsing or accepting invalid directions fails this test.
    test(
        'parses inbound/outbound/unknown context and rejects unsupported directions',
        () {
      final event = SocialConcernEvent.fromJson({
        'id': 'se-1',
        'app': 'whatsapp',
        'contact': 'Peer',
        'severity': 'warning',
        'preview': 'Flagged line',
        'flaggedDirection': 'outbound',
        'concernTypes': ['cyberbullying'],
        'contextBefore': [
          {'text': 'before 1', 'direction': 'inbound'},
          {'text': 'before 2', 'direction': 'outbound'},
          {'text': 'neutral context', 'direction': 'unknown'},
          {'text': '   ', 'direction': 'inbound'},
          {'text': 'bad dir', 'direction': 'sideways'},
        ],
        'contextAfter': [
          {'text': 'after 1', 'direction': 'outbound'},
        ],
      });

      expect(event.hasContext, isTrue);
      expect(event.flaggedDirection, 'outbound');
      expect(event.contextBefore.map((l) => '${l.direction}:${l.text}'), [
        'inbound:before 1',
        'outbound:before 2',
        'unknown:neutral context',
      ]);
      expect(event.contextAfter.map((l) => '${l.direction}:${l.text}'), [
        'outbound:after 1',
      ]);

      final legacy = SocialConcernEvent.fromJson({
        'id': 'se-2',
        'app': 'whatsapp',
        'contact': 'Peer',
        'severity': 'info',
        'preview': 'Legacy single line',
      });
      expect(legacy.hasContext, isFalse);
      expect(legacy.flaggedDirection, isNull);
      expect(legacy.contextBefore, isEmpty);
      expect(legacy.contextAfter, isEmpty);
    });
  });

  group('#1305 item 7 — SocialContextThread & Social vault rendering', () {
    const before = [
      SocialContextLine(text: 'Earlier line one', direction: 'inbound'),
      SocialContextLine(text: 'Earlier line two', direction: 'outbound'),
      SocialContextLine(text: 'Earlier line three', direction: 'inbound'),
    ];
    const after = [
      SocialContextLine(text: 'Later line one', direction: 'outbound'),
      SocialContextLine(text: 'Later line two', direction: 'inbound'),
      SocialContextLine(text: 'Later line three', direction: 'outbound'),
    ];

    // Mutant: omitting contextBefore/contextAfter, reverting "Later messages", or dropping
    // flaggedDirection rendering in ConcernsSection fails this test.
    testWidgets(
        'ConcernsSection renders 3 before + flagged + 3 after with Later messages heading',
        (tester) async {
      final withContext = SocialConcernEvent(
        id: 'se-ctx',
        app: 'whatsapp',
        contact: 'Alex',
        severity: 'warning',
        preview: 'Flagged central line',
        flaggedDirection: 'outbound',
        contextBefore: before,
        contextAfter: after,
        concernTypes: const ['cyberbullying'],
        createdAt: DateTime.utc(2026, 11, 29, 10, 0),
      );
      final withoutContext = SocialConcernEvent(
        id: 'se-plain',
        app: 'whatsapp',
        contact: 'Sam',
        severity: 'warning',
        preview: 'Plain single preview',
        concernTypes: const ['cyberbullying'],
        createdAt: DateTime.utc(2026, 11, 29, 9, 0),
      );

      await tester.pumpWidget(_harness(
        child: const ConcernsSection(childId: 'child-1', concernId: 'se-ctx'),
        overrides: [
          socialConcernProvider((childId: 'child-1', eventId: 'se-ctx'))
              .overrideWith((_) async => [withContext]),
          socialEventsProvider('child-1')
              .overrideWith((_) async => [withContext, withoutContext]),
        ],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('socialContextThread')), findsOneWidget);
      expect(find.text('Earlier messages'), findsOneWidget);
      expect(find.text('Flagged message · Sent'), findsOneWidget);
      expect(find.text('Later messages'), findsOneWidget);
      expect(find.text('Earlier line one'), findsOneWidget);
      expect(find.text('Flagged central line'), findsOneWidget);
      expect(find.text('Later line three'), findsOneWidget);

      // Verify vertical ordering: before -> flagged -> after.
      final beforeTop = tester
          .getTopLeft(find.byKey(const ValueKey('socialContextBefore-0')))
          .dy;
      final flaggedTop = tester
          .getTopLeft(find.byKey(const ValueKey('socialContextFlagged')))
          .dy;
      final afterTop = tester
          .getTopLeft(find.byKey(const ValueKey('socialContextAfter-0')))
          .dy;
      expect(beforeTop, lessThan(flaggedTop));
      expect(flaggedTop, lessThan(afterTop));
    });

    // Mutant: giving Sent and Received bubbles the same colour/alignment or letting any bubble
    // exceed 85% of the row width fails this test (UI/UX Bureau #7258919544).
    testWidgets(
        'applies chat-like directional alignment, distinct colours, 1 dp received border, and <=85% width',
        (tester) async {
      await tester.pumpWidget(_harness(
        width: 390,
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: SocialContextThread(
            flaggedText:
                'Long flagged message text to exercise the 85 percent maximum width constraint cleanly',
            severity: 'warning',
            flaggedDirection: 'outbound',
            before: [
              SocialContextLine(
                text:
                    'A received message long enough to test the eighty five percent maximum bubble width cleanly',
                direction: 'inbound',
              ),
              SocialContextLine(
                text:
                    'A sent message long enough to test the eighty five percent maximum bubble width cleanly',
                direction: 'outbound',
              ),
            ],
            after: [
              SocialContextLine(text: 'Short reply', direction: 'inbound'),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final threadRect =
          tester.getRect(find.byKey(const ValueKey('socialContextThread')));
      final maxAllowed = threadRect.width * 0.85 + 0.5;

      // Received (before-0) starts at start edge; Sent (before-1) & outbound flagged sit at end edge.
      final receivedContainer = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('socialContextBefore-0')),
          matching: find.byType(Container),
        ),
      );
      final sentContainer = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('socialContextBefore-1')),
          matching: find.byType(Container),
        ),
      );
      final receivedRect = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('socialContextBefore-0')),
          matching: find.byType(Container),
        ),
      );
      final sentRect = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('socialContextBefore-1')),
          matching: find.byType(Container),
        ),
      );
      final flaggedRect =
          tester.getRect(find.byKey(const ValueKey('socialContextFlagged')));

      expect(receivedRect.width, lessThanOrEqualTo(maxAllowed));
      expect(sentRect.width, lessThanOrEqualTo(maxAllowed));
      expect(flaggedRect.width, lessThanOrEqualTo(maxAllowed));
      expect(receivedRect.left, closeTo(threadRect.left, 1.0));
      expect(sentRect.right, closeTo(threadRect.right, 1.0));
      expect(flaggedRect.right, closeTo(threadRect.right, 1.0));

      final ctx =
          tester.element(find.byKey(const ValueKey('socialContextThread')));
      final scheme = Theme.of(ctx).colorScheme;
      final tokens = ctx.tokens;
      final sentDec = sentContainer.decoration! as BoxDecoration;
      final receivedDec = receivedContainer.decoration! as BoxDecoration;
      expect(sentDec.color, scheme.primaryContainer);
      expect(receivedDec.color, tokens.surfaceVariant);
      expect(receivedDec.border,
          Border.all(color: scheme.outlineVariant, width: 1));
    });

    // Mutant: omitting context thread in SnippetVaultModal fails this test.
    testWidgets(
        'SnippetVaultModal displays the 3-before / 3-after context thread',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SnippetVaultModal(
              title: 'Alex',
              snippet: 'Flagged central line',
              severity: 'critical',
              flaggedDirection: 'inbound',
              concernTypes: ['self_harm'],
              contextBefore: before,
              contextAfter: after,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('socialContextThread')), findsOneWidget);
      expect(find.text('Flagged message · Received'), findsOneWidget);
      expect(find.text('Earlier line one'), findsOneWidget);
      expect(find.text('Flagged central line'), findsOneWidget);
      expect(find.text('Later line three'), findsOneWidget);
    });

    // Mutant: introducing fixed-width horizontal rows in SocialContextThread causes overflow at 320px/200%,
    // or reverting the Arabic Bureau label ("الرسالة التي أثارت التنبيه") fails this test.
    testWidgets(
        'renders without overflow at 320px / 200% in EN & AR RTL (light and dark)',
        (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = previousOnError);

      for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final locale in const [Locale('en'), Locale('ar')]) {
          tester.view.physicalSize = const Size(320, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(_harness(
            locale: locale,
            themeMode: themeMode,
            width: 320,
            textScale: 2.0,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SocialContextThread(
                flaggedText: locale.languageCode == 'ar'
                    ? 'رسالة مقلقة طويلة للاختبار ضمن نافذة السياق الكاملة'
                    : 'A longer flagged message to verify clean wrapping at 320px and 200 percent text scale',
                severity: 'warning',
                flaggedDirection: 'outbound',
                before: const [
                  SocialContextLine(
                      text: 'Earlier line one', direction: 'inbound'),
                  SocialContextLine(
                      text: 'Earlier line two', direction: 'outbound'),
                  SocialContextLine(
                      text: 'Neutral source context', direction: 'unknown'),
                ],
                after: after,
              ),
            ),
          ));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('socialContextThread')),
              findsOneWidget);
          expect(find.text('Neutral source context'), findsOneWidget);
          if (locale.languageCode == 'ar') {
            expect(find.text('رسائل سابقة'), findsOneWidget);
            expect(find.text('الرسالة التي أثارت التنبيه · مُرسَلة'),
                findsOneWidget);
            expect(find.text('رسائل لاحقة'), findsOneWidget);
          } else {
            expect(find.text('Earlier messages'), findsOneWidget);
            expect(find.text('Flagged message · Sent'), findsOneWidget);
            expect(find.text('Later messages'), findsOneWidget);
          }
        }
      }

      expect(
        errors.where((e) => e.exceptionAsString().contains('overflowed')),
        isEmpty,
      );
    });

    testWidgets(
        'unknown direction renders neutrally in the vault in EN & AR, light and dark',
        (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final locale in const [Locale('en'), Locale('ar')]) {
          await tester.pumpWidget(_harness(
            locale: locale,
            themeMode: themeMode,
            scroll: false,
            child: const SnippetVaultModal(
              title: 'Alex',
              snippet: 'Flagged line',
              severity: 'warning',
              flaggedDirection: 'unknown',
              concernTypes: ['cyberbullying'],
              contextBefore: [
                SocialContextLine(
                    text: 'Neutral context line', direction: 'unknown'),
              ],
            ),
          ));
          await tester.pumpAndSettle();

          final bubbleContext = tester
              .element(find.byKey(const ValueKey('socialContextBefore-0')));
          final l10n = AppLocalizations.of(bubbleContext);
          expect(find.text('Neutral context line'), findsOneWidget);
          expect(find.text(l10n.socialContextDirectionInbound), findsNothing);
          expect(find.text(l10n.socialContextDirectionOutbound), findsNothing);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(
            tester,
            'context-unknown-${locale.languageCode}-${themeMode.name}-390.png',
          );
        }
      }
    });
  });
}

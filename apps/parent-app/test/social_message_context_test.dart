import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/content/snippet_vault_modal.dart';
import 'package:familyshield_parent/features/social/social_context_thread.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/social_provider.dart';
import 'package:familyshield_parent/providers/social_vote_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

Widget _harness({
  required Widget child,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double width = 400,
  double textScale = 1.0,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      locale: locale,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 900),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
}

void main() {
  group('#1305 item 7 — SocialConcernEvent context model', () {
    // Mutant: dropping contextBefore/contextAfter parsing or accepting invalid directions fails this test.
    test('parses inbound/outbound contextBefore and contextAfter and ignores malformed entries', () {
      final event = SocialConcernEvent.fromJson({
        'id': 'se-1',
        'app': 'whatsapp',
        'contact': 'Peer',
        'severity': 'warning',
        'preview': 'Flagged line',
        'concernTypes': ['cyberbullying'],
        'contextBefore': [
          {'text': 'before 1', 'direction': 'inbound'},
          {'text': 'before 2', 'direction': 'outbound'},
          {'text': '   ', 'direction': 'inbound'},
          {'text': 'bad dir', 'direction': 'unknown'},
        ],
        'contextAfter': [
          {'text': 'after 1', 'direction': 'outbound'},
        ],
      });

      expect(event.hasContext, isTrue);
      expect(event.contextBefore.map((l) => '${l.direction}:${l.text}'), [
        'inbound:before 1',
        'outbound:before 2',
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
      expect(legacy.contextBefore, isEmpty);
      expect(legacy.contextAfter, isEmpty);
    });
  });

  group('#1305 item 7 — SocialContextThread & Social vault rendering', () {
    final before = const [
      SocialContextLine(text: 'Earlier line one', direction: 'inbound'),
      SocialContextLine(text: 'Earlier line two', direction: 'outbound'),
      SocialContextLine(text: 'Earlier line three', direction: 'inbound'),
    ];
    final after = const [
      SocialContextLine(text: 'Following line one', direction: 'outbound'),
      SocialContextLine(text: 'Following line two', direction: 'inbound'),
      SocialContextLine(text: 'Following line three', direction: 'outbound'),
    ];

    // Mutant: omitting contextBefore or contextAfter rendering in ConcernsSection fails this test.
    testWidgets('ConcernsSection renders 3 before + flagged + 3 after in order and hides thread when empty',
        (tester) async {
      final withContext = SocialConcernEvent(
        id: 'se-ctx',
        app: 'whatsapp',
        contact: 'Alex',
        severity: 'warning',
        preview: 'Flagged central line',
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
          socialVoteProvider('se-ctx')
              .overrideWith((_) => SocialVoteNotifier.seeded(const SocialVoteState())),
          socialVoteProvider('se-plain')
              .overrideWith((_) => SocialVoteNotifier.seeded(const SocialVoteState())),
        ],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('socialContextThread')), findsOneWidget);
      expect(find.text('Earlier messages'), findsOneWidget);
      expect(find.text('Flagged message'), findsOneWidget);
      expect(find.text('Following messages'), findsOneWidget);
      expect(find.text('Earlier line one'), findsOneWidget);
      expect(find.text('Flagged central line'), findsOneWidget);
      expect(find.text('Following line three'), findsOneWidget);

      // Verify vertical ordering: before -> flagged -> after.
      final beforeTop = tester.getTopLeft(find.byKey(const ValueKey('socialContextBefore-0'))).dy;
      final flaggedTop = tester.getTopLeft(find.byKey(const ValueKey('socialContextFlagged'))).dy;
      final afterTop = tester.getTopLeft(find.byKey(const ValueKey('socialContextAfter-0'))).dy;
      expect(beforeTop, lessThan(flaggedTop));
      expect(flaggedTop, lessThan(afterTop));
    });

    // Mutant: omitting context thread in SnippetVaultModal fails this test.
    testWidgets('SnippetVaultModal displays the 3-before / 3-after context thread', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SnippetVaultModal(
              title: 'Alex',
              snippet: 'Flagged central line',
              severity: 'critical',
              concernTypes: const ['self_harm'],
              contextBefore: before,
              contextAfter: after,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('socialContextThread')), findsOneWidget);
      expect(find.text('Earlier line one'), findsOneWidget);
      expect(find.text('Flagged central line'), findsOneWidget);
      expect(find.text('Following line three'), findsOneWidget);
    });

    // Mutant: introducing fixed-width horizontal rows in SocialContextThread causes overflow at 320px/200%.
    testWidgets('renders without overflow at 320px / 200% in English dark and Arabic RTL dark', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = previousOnError);

      for (final locale in const [Locale('en'), Locale('ar')]) {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_harness(
          locale: locale,
          themeMode: ThemeMode.dark,
          width: 320,
          textScale: 2.0,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SocialContextThread(
              flaggedText: locale.languageCode == 'ar'
                  ? 'رسالة مقلقة طويلة للاختبار ضمن نافذة السياق الكاملة'
                  : 'A longer flagged message to verify clean wrapping at 320px and 200 percent text scale',
              severity: 'warning',
              before: before,
              after: after,
            ),
          ),
        ));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('socialContextThread')), findsOneWidget);
        if (locale.languageCode == 'ar') {
          expect(find.text('رسائل سابقة'), findsOneWidget);
          expect(find.text('الرسالة المُبلَّغ عنها'), findsOneWidget);
          expect(find.text('رسائل لاحقة'), findsOneWidget);
        }
      }

      expect(
        errors.where((e) => e.exceptionAsString().contains('overflowed')),
        isEmpty,
      );
    });
  });
}

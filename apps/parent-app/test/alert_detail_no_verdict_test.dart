import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';

/// WP5 (#1375) legal guardrail: "no scores/rankings/diagnosis" on the alert surface
/// (Sched 6.1-6.2). The pack text is client-approved; this test pins the *absence* of a verdict
/// the parent could read as a professional assessment, so a future "risk score: 82" or
/// "diagnosis: bullying" line reddens the gate instead of shipping.
///
/// Mutant: add `Text('Risk score: 82')` (or any diagnosis/ranking wording) to the alert detail and
/// this test fails — see the PR for the run.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  Alert socialAlert() => Alert(
        id: 'alert-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'high',
        category: 'social_concern',
        title: 'Concerning message',
        body: 'Flagged excerpt',
        createdAt: DateTime.utc(2026, 11, 26, 11, 42),
        metadata: {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['cyberbullying'],
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-1',
          'socialMessageCount': 2,
        },
      );

  FakeApiClient api() => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Flagged excerpt',
                  'createdAt': '2026-11-26T11:42:00Z',
                },
              ],
            },
      });

  Widget harness(FakeApiClient client, Locale locale) {
    final router = GoRouter(
      initialLocation: '/alerts/alert-1',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, s) => AlertDetailScreen(
            alertId: s.pathParameters['id']!,
            initialAlert: socialAlert(),
            nowProvider: () => DateTime.utc(2026, 11, 26, 12, 0),
          ),
        ),
        GoRoute(path: '/alerts', builder: (_, __) => const Scaffold(body: Text('ALERTS'))),
        GoRoute(path: '/child/:id/social', builder: (_, __) => const Scaffold(body: Text('SOCIAL'))),
      ],
    );
    return ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(client)],
      child: MaterialApp.router(
        locale: locale,
        theme: AppTheme.light,
        themeMode: ThemeMode.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    );
  }

  /// Every character the screen paints, plain text and rich spans alike.
  List<String> paintedTexts(WidgetTester tester) {
    final texts = <String>[];
    for (final element in find.byType(Text).evaluate()) {
      final widget = element.widget as Text;
      if (widget.data != null) texts.add(widget.data!);
      final span = widget.textSpan;
      if (span != null) texts.add(span.toPlainText());
    }
    for (final element in find.byType(RichText).evaluate()) {
      final widget = element.widget as RichText;
      texts.add(widget.text.toPlainText());
    }
    return texts;
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets(
        'the alert detail reads no score, ranking or diagnosis (${locale.languageCode})',
        (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(harness(api(), locale));
      await tester.pumpAndSettle();

      final all = paintedTexts(tester).join('\n').toLowerCase();
      expect(all, isNotEmpty, reason: 'the detail must have rendered before this guard means anything');
      // Legal rule, not a style preference: a severity label is fine, a verdict is not.
      // Both locales are checked in both runs: an Arabic verdict must not pass the (ar) case just
      // because the regexes were English (Neon's finding on this PR). Arabic patterns are the
      // Bureau-reviewed terms Neon supplied; none of them occurs on this screen today.
      const verdicts = {
        'score': [r'\bscore\b', r'(درجة|درجات|نقاط|تقييم)'],
        'ranking': [r'\branking\b', r'(ترتيب|تصنيف)'],
        'diagnosis': [r'\bdiagnos(is|ed|tic)?\b', r'(تشخيص|مشخّ?ص|مُشخّ?ص)'],
      };
      verdicts.forEach((label, patterns) {
        for (final pattern in patterns) {
          expect(RegExp(pattern).hasMatch(all), isFalse,
              reason: 'no $label may be shown to the parent (pattern $pattern)');
        }
      });
    });
  }
}

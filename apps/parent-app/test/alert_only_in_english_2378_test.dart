import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/widgets/english_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #2378: the server can send an alert that this app has no text for yet. The parent sees the server's English, and
/// on the alert's page a sentence that says why.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  const english = 'Something new happened on this phone.';
  Map<String, dynamic> json({String? key = 'alertBodyFromALaterVersion', String category = 'tamper', String body = english}) => {
        'id': 'al-new',
        'childId': 'child-1',
        'severity': 'warning',
        'category': category,
        'title': 'New',
        'body': body,
        'createdAt': '2026-12-26T06:00:00.000Z',
        'acknowledged': false,
        'metadata': {if (key != null) 'bodyKey': key},
      };

  Future<void> pump(WidgetTester tester, Widget screen, Locale locale, {bool p14 = true}) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {
            'items': [json()],
            'meta': {'total': 1, 'page': 1, 'limit': 20},
          },
      'GET /v1/access-requests': (_) => {'requests': []},
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api), p14AlertsEnabledProvider.overrideWithValue(p14)],
      child: localizedTestApp(screen, locale: locale),
    ));
    await tester.pumpAndSettle();
  }

  void expectEnglishFromTheLeft(WidgetTester tester) {
    final text = tester.widget<Text>(find.descendant(of: find.byType(EnglishText), matching: find.byType(Text)));
    expect(text.textDirection, TextDirection.ltr);
    expect(text.textAlign, TextAlign.left);
    // A screen reader takes the language from here.
    expect((text.textSpan! as TextSpan).locale, const Locale('en'));
    expect(text.textSpan!.toPlainText(), english);
  }

  for (final locale in AppLocalizations.supportedLocales) {
    final lang = locale.languageCode;
    final why = lookupAppLocalizations(locale).alertOnlyInEnglish;

    // Mutants: the sentence first or in the list; the text from the right; the sentence in an English app.
    testWidgets('an alert this app has no text for, $lang', (tester) async {
      final isEnglish = lang == 'en';
      final alert = Alert.fromJson(json());
      await pump(tester, AlertDetailScreen(alertId: alert.id, initialAlert: alert), locale);
      expect(find.text(english), findsOneWidget);
      expect(find.text(why), isEnglish ? findsNothing : findsOneWidget);
      expect(find.byType(EnglishText), isEnglish ? findsNothing : findsOneWidget);
      if (!isEnglish) {
        expectEnglishFromTheLeft(tester);
        expect(tester.getTopLeft(find.text(why)).dy, greaterThan(tester.getBottomLeft(find.text(english)).dy));
      }

      await pump(tester, const AlertsP14Screen(liveRefreshInterval: Duration.zero), locale);
      expect(find.text(english), findsOneWidget);
      expect(find.text(why), findsNothing);
      if (!isEnglish) expectEnglishFromTheLeft(tester);

      await pump(tester, const AlertsScreen(), locale, p14: false);
      await tester.tap(find.byType(ListTile).first);
      await tester.pumpAndSettle();
      expect(find.text(why), isEnglish ? findsNothing : findsOneWidget);
      if (!isEnglish) expectEnglishFromTheLeft(tester);
    });
  }

  // Mutants: drop one condition.
  test('only the English text of an alert with a text key counts', () {
    bool only(Map<String, dynamic> alert, String shown, [String lang = 'fr']) =>
        isAlertTextOnlyInEnglish(Alert.fromJson(alert), shown, lang);
    expect(only(json(), english), isTrue);
    expect(only(json(), english, 'en'), isFalse);
    expect(only(json(), english, 'en_GB'), isFalse);
    expect(only(json(), 'Un texte français.'), isFalse);
    expect(only(json(key: null), english), isFalse);
    expect(only(json(category: 'ring'), english), isFalse);
    expect(only(json(body: ' '), ' '), isFalse);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/auth/create_account_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1371 Approval 1 (Schedule 3.3): the screen renders the server's approved pack verbatim and carries
/// no legal copy of its own. These rows pin the block, the gating, the document labels the server sends,
/// the locale that is recorded, and the error state for an incomplete pack — with synthetic fixtures only
/// (the server has not enabled the real copy yet).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  /// Plain notice, no markdown: every link label comes from `documents.*.label`, which is the contract
  /// Codex fixed on #1390.
  Map<String, dynamic> approval1Copy({
    String? billingAddendum,
    bool withBillingDocument = false,
    bool omitCoreDataFlow = false,
    String textVersion = 'approval1-v1',
    String approval1Locale = 'en',
  }) =>
      {
        'textVersion': 'approval1-v1',
        'purposes': [
          {
            'key': 'terms_privacy',
            'required': true,
            'text': 'Legacy sentence that must not render when Approval 1 is served.',
            'textHash': 'sha256-legacy',
            'links': {
              'terms': 'https://osratech.com/terms',
              'privacy': 'https://osratech.com/privacy',
            },
          },
        ],
        'approval1': {
          'textVersion': textVersion,
          'locale': approval1Locale,
          'textHash': 'sha256-approval1-en',
          'title': 'Before you create your account',
          'notice': 'Plain approved notice with no markdown at all.',
          'checkboxLabel': 'I accept the Approval 1 notice.',
          'acceptLabel': 'Accept and continue',
          'documents': {
            'terms': {
              'label': 'Terms of Use',
              'href': 'https://osratech.com/terms',
              'version': 'terms-v2',
              'sha256': 'sha256-terms',
            },
            'privacy': {
              'label': 'Privacy Policy',
              'href': 'https://osratech.com/privacy',
              'version': 'privacy-v2',
              'sha256': 'sha256-privacy',
            },
            if (!omitCoreDataFlow)
              'coreDataFlow': {
                'label': 'Data flow',
                'href': 'https://osratech.com/data-flow',
                'version': 'flow-v1',
                'sha256': 'sha256-flow',
              },
            if (withBillingDocument)
              'billing': {
                'href': 'https://osratech.com/billing',
                'version': 'billing-v1',
                'sha256': 'sha256-billing',
              },
          },
          if (billingAddendum != null) 'billingAddendum': billingAddendum,
        },
      };

  Map<String, dynamic> legacyCopy() => {
        'textVersion': 'signup-v1',
        'purposes': [
          {
            'key': 'terms_privacy',
            'required': true,
            'text': 'I accept the [Terms](https://osratech.com/terms).',
            'textHash': 'sha256-legacy',
            'links': {
              'terms': 'https://osratech.com/terms',
              'privacy': 'https://osratech.com/privacy',
            },
          },
        ],
      };

  Future<FakeApiClient> api(Map<String, dynamic> copyBody, {FakeRoute? register}) async {
    return FakeApiClient({
      ...standardRoutes(),
      'GET /v1/consent-copy': (_) => copyBody,
      if (register != null) 'POST /v1/auth/register': register,
    });
  }

  Future<void> pumpSignUp(WidgetTester tester, FakeApiClient client) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(client)],
      child: localizedTestApp(const CreateAccountScreen()),
    ));
    await tester.pumpAndSettle();
  }

  Finder fieldByLabel(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(TextField));

  FilledButton button(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byKey(const ValueKey('createAccountButton')));

  testWidgets('Approval 1 renders the plain notice verbatim, its document labels, and gates the action',
      (tester) async {
    await pumpSignUp(tester, await api(approval1Copy()));

    expect(find.byKey(const ValueKey('approval1Title')), findsOneWidget);
    expect(find.text('Before you create your account'), findsOneWidget);
    // Verbatim: the notice has no markdown, so the paragraph is exactly what the server sent.
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('approval1Notice'))).data,
      'Plain approved notice with no markdown at all.',
    );
    expect(find.text('I accept the Approval 1 notice.'), findsOneWidget);

    // All three required links render even though the notice carries no markdown.
    expect(find.byKey(const ValueKey('approval1Link-terms')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Link-privacy')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Link-coreDataFlow')), findsOneWidget);
    expect(find.text('Terms of Use'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Data flow'), findsOneWidget);

    // The box sits above the links, and the action is inactive until it is ticked.
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('approval1CheckboxLabel'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('approval1Link-terms'))).dy),
    );
    expect(find.descendant(
      of: find.byKey(const ValueKey('createAccountButton')),
      matching: find.text('Accept and continue'),
    ), findsOneWidget);
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);
    expect(button(tester).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('approval1CheckboxLabel')));
    await tester.pumpAndSettle();
    expect(button(tester).onPressed, isNotNull);
  });

  testWidgets('a document with no label gets no button, and the billing addendum renders when served',
      (tester) async {
    await pumpSignUp(
      tester,
      await api(approval1Copy(
        billingAddendum: 'Billing terms apply where a price is shown.',
        withBillingDocument: true,
      )),
    );

    // The billing document carries no label and the notice carries no markdown, so no word is invented.
    expect(find.byKey(const ValueKey('approval1Link-billing')), findsNothing);
    expect(find.byKey(const ValueKey('approval1BillingAddendum')), findsOneWidget);
    expect(find.text('Billing terms apply where a price is shown.'), findsOneWidget);
  });

  testWidgets('a copy without approval1 keeps the legacy consent row', (tester) async {
    await pumpSignUp(tester, await api(legacyCopy()));

    expect(find.byKey(const ValueKey('consentTermsText')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Title')), findsNothing);
    expect(find.descendant(
      of: find.byKey(const ValueKey('createAccountButton')),
      matching: find.text('Create account'),
    ), findsOneWidget);
    expect(button(tester).onPressed, isNotNull);
  });

  testWidgets('register sends the Approval 1 textVersion and its own locale, not the UI locale',
      (tester) async {
    Map<String, dynamic>? sent;
    final client = await api(
      approval1Copy(textVersion: 'approval1-ar-v1', approval1Locale: 'ar'),
      register: (req) {
        sent = Map<String, dynamic>.from(req.body as Map);
        return {'token': 'jwt-token'};
      },
    );
    await pumpSignUp(tester, client);

    await tester.enterText(fieldByLabel('Family name'), 'Rivera');
    await tester.enterText(fieldByLabel('Your name'), 'Sam');
    await tester.enterText(fieldByLabel('Email'), 'new@osratech.com');
    await tester.enterText(fieldByLabel('Password'), 'twelve-chars-ok');
    await tester.tap(find.byKey(const ValueKey('approval1CheckboxLabel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('createAccountButton')));
    await tester.pumpAndSettle();

    expect(sent, isNotNull);
    final consents = sent!['consents'] as Map;
    expect(consents['termsPrivacy'], isTrue);
    expect(consents['textVersion'], 'approval1-ar-v1');
    // The UI is English in this test; the pack says Arabic, and the pack is what was shown.
    expect(consents['locale'], 'ar');
  });

  testWidgets('an approval1 block missing a required document is an error, not the legacy row',
      (tester) async {
    await pumpSignUp(tester, await api(approval1Copy(omitCoreDataFlow: true)));

    expect(find.byKey(const ValueKey('approval1Retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Title')), findsNothing);
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);
    expect(find.byKey(const ValueKey('createAccountButton')), findsNothing);
  });

  testWidgets('an approval1 block with a blank textVersion is an error too', (tester) async {
    await pumpSignUp(tester, await api(approval1Copy(textVersion: '')));

    expect(find.byKey(const ValueKey('approval1Retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);
    expect(find.byKey(const ValueKey('createAccountButton')), findsNothing);
  });

  testWidgets('a present non-object approval1 is invalid, not an absent key', (tester) async {
    final broken = Map<String, dynamic>.from(legacyCopy());
    broken['approval1'] = 'not-a-map';
    await pumpSignUp(tester, await api(broken));

    expect(find.byKey(const ValueKey('approval1Retry')), findsOneWidget);
    // The legacy row must not appear: a broken pack is not permission to use the old flow.
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);
    expect(find.byKey(const ValueKey('createAccountButton')), findsNothing);
  });

  testWidgets('a required document missing its sha256 is incomplete', (tester) async {
    final broken = Map<String, dynamic>.from(approval1Copy());
    final block = Map<String, dynamic>.from(broken['approval1'] as Map);
    final documents = Map<String, dynamic>.from(block['documents'] as Map);
    final terms = Map<String, dynamic>.from(documents['terms'] as Map)..remove('sha256');
    documents['terms'] = terms;
    block['documents'] = documents;
    broken['approval1'] = block;

    await pumpSignUp(tester, await api(broken));

    expect(find.byKey(const ValueKey('approval1Retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);
    expect(find.byKey(const ValueKey('createAccountButton')), findsNothing);
  });
}

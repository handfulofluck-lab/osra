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
/// no legal copy of its own. These rows pin the block, the gating, the link labels and the version the
/// register call sends, using synthetic fixtures only (the server has not enabled the real copy yet).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  Map<String, dynamic> approval1Copy({
    String? billingAddendum,
    bool withBillingDocument = false,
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
          'textVersion': 'approval1-v1',
          'locale': 'en',
          'textHash': 'sha256-approval1-en',
          'title': 'Before you create your account',
          'notice':
              'Read the [Terms](https://osratech.com/terms), the [Privacy Policy](https://osratech.com/privacy) and the [data flow](https://osratech.com/data-flow).',
          'checkboxLabel': 'I accept the Approval 1 notice.',
          'acceptLabel': 'Accept and continue',
          'documents': {
            'terms': {
              'href': 'https://osratech.com/terms',
              'version': 'terms-v2',
              'sha256': 'sha256-terms',
            },
            'privacy': {
              'href': 'https://osratech.com/privacy',
              'version': 'privacy-v2',
              'sha256': 'sha256-privacy',
            },
            'coreDataFlow': {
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

  testWidgets('Approval 1 renders the server title, notice and checkbox, and gates the accept action',
      (tester) async {
    await pumpSignUp(tester, await api(approval1Copy()));

    expect(find.byKey(const ValueKey('approval1Title')), findsOneWidget);
    expect(find.text('Before you create your account'), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Notice')), findsOneWidget);
    expect(find.textContaining('Read the Terms'), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1CheckboxLabel')), findsOneWidget);
    // The server's accept label replaces "Create account" in this flow.
    expect(find.descendant(
      of: find.byKey(const ValueKey('createAccountButton')),
      matching: find.text('Accept and continue'),
    ), findsOneWidget);
    // Legacy wording must not leak through when Approval 1 is served.
    expect(find.byKey(const ValueKey('consentTermsText')), findsNothing);

    // Claude's order: the box sits above the document links, so the acceptance is read first.
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('approval1CheckboxLabel'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('approval1Link-terms'))).dy),
    );
    // Inactive until the box is ticked (Claude's shape), then active.
    expect(button(tester).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('approval1CheckboxLabel')));
    await tester.pumpAndSettle();
    expect(button(tester).onPressed, isNotNull);
  });

  testWidgets('only documents the notice names get a link, and the billing addendum renders when served',
      (tester) async {
    await pumpSignUp(
      tester,
      await api(approval1Copy(
        billingAddendum: 'Billing terms apply where a price is shown.',
        withBillingDocument: true,
      )),
    );

    expect(find.byKey(const ValueKey('approval1Link-terms')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Link-privacy')), findsOneWidget);
    expect(find.byKey(const ValueKey('approval1Link-coreDataFlow')), findsOneWidget);
    // The notice puts no label on the billing href, so no button is invented for it.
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
    // Legacy rule: the button is not disabled; the box's error is the answer.
    expect(button(tester).onPressed, isNotNull);
  });

  testWidgets('register sends the Approval 1 textVersion it displayed', (tester) async {
    Map<String, dynamic>? sent;
    final client = await api(
      approval1Copy(),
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
    expect(consents['textVersion'], 'approval1-v1');
    expect(consents['locale'], 'en');
  });
}

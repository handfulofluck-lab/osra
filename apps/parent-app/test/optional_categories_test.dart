import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/features/rules/web_filter_p12_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Karim, 25 Dec: the optional web-filter category isn't part of a store build. Only a build that goes with
/// OSRA Kids Full (`--dart-define=OSRA_FULL_CHILD_HELP=true`, refused in store builds) offers it.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => debugFullChildHelp = false);

  for (final (:name, :p12, :prefix) in [
    (name: 'the web filter screen', p12: true, prefix: 'p12-category-'),
    (name: 'the older web filter tab', p12: false, prefix: 'category-'),
  ]) {
    for (final (:build, :full, :stored, :listed) in [
      (build: 'a normal build', full: false, stored: false, listed: false),
      (build: 'a normal build, turned on before', full: false, stored: true, listed: true),
      (build: 'a build that goes with Full', full: true, stored: false, listed: true),
    ]) {
      // Mutants: listing kOptionalWebCategories directly fails the first row; listing it only with the switch
      // fails the second, where a parent could no longer switch it off.
      testWidgets('$name, $build: the optional category is ${listed ? 'listed' : 'absent'}', (tester) async {
        tester.view.physicalSize = const Size(420, 6000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugFullChildHelp = full;
        final api = FakeApiClient(standardRoutes(blockedCategories: ['pornography', if (stored) 'lgbt']));
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p12WebFilterEnabledProvider.overrideWithValue(p12),
          ],
          child: localizedTestApp(
            const RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.webFilter),
          ),
        ));
        await tester.pumpAndSettle();

        // The list itself is there, so an absent row is not an empty page.
        expect(find.byKey(ValueKey('${prefix}ai_chatbots')), findsOneWidget);
        expect(find.byKey(ValueKey('$prefix${kOptionalWebCategories.single}')), listed ? findsOneWidget : findsNothing);

        if (!stored) return;
        await tester.tap(find.byKey(ValueKey('${prefix}lgbt')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final saved = api.calls('PATCH', '/v1/rules/child-1').single.body['webFilter'] as Map;
        expect(saved['blockedCategories'], ['pornography']);
      });
    }
  }
}

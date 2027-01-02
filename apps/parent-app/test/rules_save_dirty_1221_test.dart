import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'test_app.dart';
import 'rules_sections.dart';

/// #1221: Save on Edit rules is offered only for a changed form, and leaving with unsaved edits asks.
///
/// Mutants, each failing the row named beside it:
/// - `onPressed: (_saved != null && !_saving) ? _save : null` (the old line): rows 1 and 2.
/// - Drop the `changesFrom(saved).isEmpty` return in `_save()`: nothing here (the button already guards
///   it); it is the second lock for a Retry tapped on a banner after the form was put back.
/// - Leave `_saved` unset after a successful save: row 2 (Save stays enabled).
/// - `canPop: true`: rows 3 and 4 (no prompt). `canPop: false` always: row 5 (a clean form cannot leave).
/// - Drop the pop after "Leave anyway": row 4.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<FakeApiClient> pumpEditor(WidgetTester tester) async {
    final payload = ruleSetPayload('child-1');
    payload['screenTime'] = {
      ...Map<String, dynamic>.from(payload['screenTime'] as Map),
      'dailyLimitMinutes': 180,
      'weekendLimitMinutes': 240,
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => payload,
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const RulesEditorScreen(childId: 'child-1')),
              ),
              child: const Text('open editor'),
            ),
          ),
        ),
      )),
    ));
    await tester.tap(find.text('open editor'));
    await tester.pumpAndSettle();
    return api;
  }

  final saveButton = find.byKey(const ValueKey('rules-save-button'));
  bool saveEnabled(WidgetTester tester) => tester.widget<FilledButton>(saveButton).onPressed != null;

  Future<double> moveDailyLimit(WidgetTester tester, {double? to}) async {
    await openRule(tester, RulesSection.limits);
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    final before = slider.value;
    slider.onChanged!(to ?? (before > slider.min ? slider.min : slider.max));
    await tester.pumpAndSettle();
    return before;
  }

  testWidgets('#1221 1: Save is disabled on open, enabled by an edit, and disabled again when the edit is put back', (tester) async {
    final api = await pumpEditor(tester);
    expect(saveEnabled(tester), isFalse, reason: 'nothing has changed yet');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty, reason: 'an unchanged form sends nothing');

    final original = await moveDailyLimit(tester);
    expect(saveEnabled(tester), isTrue);

    await moveDailyLimit(tester, to: original);
    expect(saveEnabled(tester), isFalse, reason: 'the form matches the saved rules again');
  });

  testWidgets('#1221 2: a successful save says Rules saved and Save goes back to disabled', (tester) async {
    final api = await pumpEditor(tester);
    await moveDailyLimit(tester);
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
    expect(find.text(l10n.rulesSaved), findsOneWidget);
    expect(saveEnabled(tester), isFalse);

    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1), reason: 'no second PATCH for the same rules');
  });

  testWidgets('#1221 3: Back with unsaved edits asks, and Stay keeps the edit on screen', (tester) async {
    await pumpEditor(tester);
    await moveDailyLimit(tester);
    await backToRules(tester);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rules-discard-dialog')), findsOneWidget);
    expect(find.text(l10n.mfaCodesLeaveTitle), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('rules-discard-stay')));
    await tester.pumpAndSettle();
    expect(find.byType(RulesEditorScreen), findsOneWidget);
    expect(saveEnabled(tester), isTrue, reason: 'the edit is still there to save');
  });

  testWidgets('#1221 4: Leave anyway closes the editor without saving', (tester) async {
    final api = await pumpEditor(tester);
    await moveDailyLimit(tester);
    await backToRules(tester);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rules-discard-leave')));
    await tester.pumpAndSettle();

    expect(find.byType(RulesEditorScreen), findsNothing);
    expect(find.text('open editor'), findsOneWidget);
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
  });

  testWidgets('#1221 5: Back from an unchanged form leaves at once, with no prompt', (tester) async {
    await pumpEditor(tester);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rules-discard-dialog')), findsNothing);
    expect(find.byType(RulesEditorScreen), findsNothing);
  });

  testWidgets('#1221 6: the system Back button asks too', (tester) async {
    await pumpEditor(tester);
    await moveDailyLimit(tester);

    // The first Back only closes the rule; the second would leave the editor, so that one asks.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rules-discard-dialog')), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rules-discard-dialog')), findsOneWidget);
    expect(find.byType(RulesEditorScreen), findsOneWidget);
  });
}

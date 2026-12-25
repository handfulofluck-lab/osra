import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';

/// #1220: a rule snackbar belongs to the Apps tab. It must not follow the
/// parent to another tab or to a pushed route (the Web filter editor), where
/// it would read as a message about the wrong screen.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpAppsTab(WidgetTester tester, FakeApiClient api) async {
    final router = GoRouter(
      initialLocation: '/child/child-1',
      routes: appRoutes,
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p09AppsEnabledProvider.overrideWithValue(true),
        ],
        child: MaterialApp.router(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tab = find.text('Apps');
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  /// P-09 keeps every app's three rule words on its row; Allow is the action
  /// that speaks through the snackbar (with Undo).
  Future<void> allowGame(WidgetTester tester) async {
    final allow = find.byKey(const ValueKey('appAction-allow-com.example.game'));
    await tester.ensureVisible(allow);
    await tester.pumpAndSettle();
    await tester.tap(allow);
    // The fake HTTP chain resolves over a few frames, then the snackbar animates in.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('the Allow snackbar dismisses itself on a fixed clock, Undo or not', (tester) async {
    await pumpAppsTab(tester, FakeApiClient(standardRoutes()));
    await allowGame(tester);

    expect(find.text('Game allowed'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    // The mutant this catches: an action-bearing SnackBar defaults to
    // `persist: true`, so without `persist: false` the timer fires and returns
    // without hiding it — the snackbar stays until the parent leaves the tab.
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('the Allow snackbar does not follow the parent into the Web filter editor', (tester) async {
    // A phone's height: the button and the app row are on screen together under the taller top bar (Karim 24 Dec).
    tester.view.physicalSize = const Size(800, 900) * tester.view.devicePixelRatio;
    addTearDown(tester.view.reset);
    await pumpAppsTab(tester, FakeApiClient(standardRoutes()));
    await allowGame(tester);
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('appsTabManageAppsButton')));
    await tester.pumpAndSettle();

    expect(find.byType(RulesEditorScreen), findsOneWidget);
    // The mutant this catches: with the root ScaffoldMessenger the snackbar is
    // re-hosted by the pushed screen's Scaffold and found here.
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Game allowed'), findsNothing);
  });

  testWidgets('the Allow snackbar is gone after switching tabs', (tester) async {
    await pumpAppsTab(tester, FakeApiClient(standardRoutes()));
    await allowGame(tester);
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });
}

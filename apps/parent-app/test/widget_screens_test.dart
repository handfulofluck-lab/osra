import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart' show Child, kRecommendedCategories;
import 'package:familyshield_parent/app.dart' show FamilyShieldApp, routerProvider;
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/controls_provider.dart' show ChildInternetStatus;
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart' show debugFullChildHelp;

import 'consent_boxes.dart';
import 'birth_date_picker.dart';
import 'fake_api_client.dart';
import 'test_app.dart';
import 'rules_sections.dart';

void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    // These tests exercise the normal login/dashboard routing; the first-run
    // wizard has its own suite (test/onboarding_test.dart).
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  /// Pumps [home] inside a ProviderScope with the fake API client. When
  /// [surface] is given, the logical screen size is set (and reset afterwards).
  Future<void> pumpScreen(WidgetTester tester, Widget home, FakeApiClient api, {Size? surface}) async {
    if (surface != null) {
      tester.view.physicalSize = surface;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(home),
    ));
    await tester.pumpAndSettle();
  }

  /// Drains every exception recorded by the test binding (layout overflows
  /// surface here); callers assert the list is empty.
  List<Object> drainExceptions(WidgetTester tester) {
    final exceptions = <Object>[];
    while (true) {
      final e = tester.takeException();
      if (e == null) return exceptions;
      exceptions.add(e);
    }
  }

  /// Lets a fake-Dio request chain complete: Dio dispatches through chained
  /// zero-duration Timers, which only fire when fake time advances — bare
  /// pump() does not advance it and pumpAndSettle may return before the chain
  /// finishes, so pump with explicit durations instead.
  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Finds the TextField whose InputDecoration label is [label].
  Finder fieldByLabel(String label) => find.ancestor(of: find.text(label), matching: find.byType(TextField));

  /// Scrolls the Sign in button into view (the MFA code field can push it
  /// below the fold on the small default test viewport) and taps it.
  Future<void> tapSignIn(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.text('Sign in'), 100, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign in'));
  }

  /// The vertical Scrollable of the rules editor's web-filter list (the
  /// TextFields inside it carry their own horizontal Scrollables).
  Finder webFilterScrollable() => find.descendant(
        of: find.byKey(const ValueKey('webFilterList')),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical),
      );

  group('LoginScreen', () {
    testWidgets('renders server, email and password fields', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const LoginScreen(), api);

      expect(find.text('OSRA'), findsOneWidget);
      expect(fieldByLabel('Server'), findsOneWidget);
      expect(fieldByLabel('Email'), findsOneWidget);
      expect(fieldByLabel('Password'), findsOneWidget);
      // #1259: the authenticator code is asked for on its own second step, only when the account
      // has two-step verification on. The first step never shows it.
      expect(fieldByLabel('Authenticator code'), findsNothing);
      expect(find.text('Only if two-step verification is on for your account.'), findsNothing);
      expect(find.text('Sign in'), findsOneWidget);
    });

    testWidgets('invalid server URL shows an inline error and skips the login call', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const LoginScreen(), api);

      // 'http://' has no host — invalid. (Hyphenated single-label hostnames like
      // 'my-server' are now accepted LAN hosts, so they can't serve as the bad input.)
      await tester.enterText(fieldByLabel('Server'), 'http://');
      await tapSignIn(tester);
      await tester.pumpAndSettle();

      expect(find.text('Enter a valid server, e.g. http://192.168.1.5:3000'), findsOneWidget);
      expect(api.calls('POST', '/v1/auth/login'), isEmpty);
    });

    testWidgets('failed sign-in shows the server error text', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const LoginScreen(), api);

      await tester.enterText(fieldByLabel('Server'), 'http://testserver');
      await tester.enterText(fieldByLabel('Email'), 'qa@osratech.com');
      await tester.enterText(fieldByLabel('Password'), 'wrong-password');
      await tapSignIn(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/auth/login'), hasLength(1));
      final en = lookupAppLocalizations(const Locale('en'));
      expect(find.text(en.onboardingWrongPassword), findsOneWidget);
      expect(find.text('invalid_credentials'), findsNothing);
    });

    // NOTE: success navigation is asserted by pumping the REAL app router
    // (FamilyShieldApp from lib/app.dart) — so the auth redirect and the
    // context.go('/') in LoginScreen._submit are exercised end-to-end.
    testWidgets('successful sign-in navigates to the dashboard', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const FamilyShieldApp(),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);

      await tester.enterText(fieldByLabel('Server'), 'http://testserver');
      await tester.enterText(fieldByLabel('Email'), 'qa@osratech.com');
      await tester.enterText(fieldByLabel('Password'), 'good-password');
      await tapSignIn(tester);
      await tester.pumpAndSettle();

      final router = ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)))
          .read(routerProvider);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/');
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Sam'), findsOneWidget);
    });

    testWidgets('a locked build hides the server field outside debug', (tester) async {
      const builtIn = 'https://api.osratech.com';
      final api = FakeApiClient(standardRoutes());
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          serverUrlProvider.overrideWith((_) => ServerUrlNotifier(api, builtIn: builtIn)),
        ],
        child: localizedTestApp(const LoginScreen(debug: false, builtIn: builtIn)),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('loginServerField')), findsNothing);
      expect(find.text('Server'), findsNothing);
      // The read-only caption stays: the built-in server is shown, not editable/redirectable.
      expect(find.text('Server: https://api.osratech.com'), findsOneWidget);
    });

    testWidgets('debug keeps the server field visible and locked to the built-in value', (tester) async {
      const builtIn = 'https://api.osratech.com';
      final api = FakeApiClient(standardRoutes());
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          serverUrlProvider.overrideWith((_) => ServerUrlNotifier(api, builtIn: builtIn)),
        ],
        child: localizedTestApp(const LoginScreen(debug: true, builtIn: builtIn)),
      ));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byKey(const ValueKey('loginServerField')));
      expect(field.readOnly, isTrue);
      expect(field.enabled, isFalse);
      expect(field.controller!.text, builtIn);
    });
  });

  group('DashboardScreen', () {
    testWidgets('renders child cards with status chips; battery chip hidden at 0%', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);

      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Sam'), findsOneWidget);
      // #601: the word is the server's `status`, so a device it calls online reads online however old
      // its `lastSeen` is. Sam's is 2h old and still online — the row below uses four hours.
      expect(find.text('online'), findsNWidgets(2));
      expect(find.text('offline'), findsNothing);
      // Battery chip shown for 55%, hidden for 0%.
      expect(find.text('55%'), findsOneWidget);
      expect(find.text('0%'), findsNothing);
    });

    /// Issue #601: the API's `status` is the server's judgement and it wins the word; `lastSeen` is
    /// shown beside it as an age by the device card. The app used to override the word with a local
    /// 15-minute window, which reported a healthy suspended iPhone — one that had last fetched its
    /// rules four hours ago — as offline while `GET /v1/devices` answered `online`.
    ///
    /// Mutant: put `isDeviceOnline(d.lastSeen)` back in `ChildCard` and this row goes red.
    testWidgets('a device the server calls online renders online with a four-hour-old lastSeen', (tester) async {
      final api = FakeApiClient(
        standardRoutes(familyMe: familyMeTwoChildren(samLastSeen: const Duration(hours: 4))),
      );
      await pumpScreen(tester, const DashboardScreen(), api);

      final samCard = find.ancestor(of: find.text('Sam'), matching: find.byType(Card));
      expect(find.descendant(of: samCard, matching: find.text('online')), findsOneWidget);
      expect(find.descendant(of: samCard, matching: find.text('offline')), findsNothing);
    });

    testWidgets('pull-to-refresh refetches the family overview', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);
      expect(api.calls('GET', '/v1/family/me'), hasLength(1));

      await tester.fling(find.byType(ListView).first, const Offset(0, 400), 900);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(api.calls('GET', '/v1/family/me').length, greaterThanOrEqualTo(2));
    });

    testWidgets('FAB opens the add-child dialog; creating a child POSTs with consent', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);

      await tester.tap(find.text('Add child'));
      await tester.pumpAndSettle();
      expect(find.text('Parental consent'), findsOneWidget);

      // #1291: the parent ticks the declaration before Continue does anything.
      await tickConsentBoxes(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Child details'), findsOneWidget);

      await tester.enterText(fieldByLabel('Child name'), 'New Kid');
      // #1372: the birth year has no default, so the parent has to type one.
      final birthDate = DateTime(DateTime.now().year - 10, 1, 9);
      await pickBirthDate(tester, const ValueKey('addChildBirthDate'), birthDate);
      final dialog = find.byType(AlertDialog);
      await tester.tap(find.descendant(of: dialog, matching: find.text('Add child')));
      await tester.pumpAndSettle();

      final posts = api.calls('POST', '/v1/family/children');
      expect(posts, hasLength(1));
      expect(posts.single.body['displayName'], 'New Kid');
      expect(posts.single.body['birthDate'], '${birthDate.year}-01-09');
      expect(posts.single.body['consent'], isA<Map>());
      expect((posts.single.body['consent'] as Map)['jurisdiction'], 'US');
      expect((posts.single.body['consent'] as Map)['method'], 'checkbox_attestation');
      expect((posts.single.body['consent'] as Map)['childAgreed'], isTrue);
      // Dialog closed and the family was refetched.
      expect(find.byType(AlertDialog), findsNothing);
      expect(api.calls('GET', '/v1/family/me').length, greaterThanOrEqualTo(2));
    });

    testWidgets('alerts icon shows the unacknowledged badge count', (tester) async {
      final api = FakeApiClient(standardRoutes(unacked: 3));
      await pumpScreen(tester, const DashboardScreen(), api);

      final badge = find.byType(Badge);
      expect(badge, findsOneWidget);
      expect(find.descendant(of: badge, matching: find.text('3')), findsOneWidget);
    });
  });

  group('ChildDetailScreen Overview tab', () {
    testWidgets('renders the device card with fresh status and battery chip', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      expect(find.text('Pixel 7a'), findsOneWidget);
      expect(find.text('Android 14 · online'), findsOneWidget);
      expect(find.text('55%'), findsOneWidget);
      expect(find.text('Last seen: never'), findsNothing);
    });

    /// Issue #601, the capability half + M4 (#1305): the API's stored report reaches Settings > Permissions,
    /// while Child Overview keeps the device card free of the inline permission list.
    testWidgets('a device with a stored report shows its features in PermissionsScreen and omits them on Child Overview', (tester) async {
      final me = familyMeTwoChildren();
      (me['devices'] as List)[0]['setup'] = {
        'reportedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 3)).toIso8601String(),
        'stale': false,
        'features': {'lock_screen': 'ready', 'web_filter': 'degraded'},
        'missing': ['overlay'],
        'profiles': null,
        'groups': null,
      };
      final api = FakeApiClient(standardRoutes(familyMe: me));
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);
      expect(find.byKey(const ValueKey('phoneSetupSection')), findsNothing);
      expect(find.text('Phone setup'), findsNothing);

      await pumpScreen(tester, const PermissionsScreen(), api);
      final deviceId = (me['devices'] as List)[0]['id'] as String;
      final deviceCard = find.byKey(ValueKey('permissionsDeviceCard-$deviceId'));
      expect(deviceCard, findsOneWidget);
      expect(find.descendant(of: deviceCard, matching: find.text('Phone setup')), findsOneWidget);
      expect(find.descendant(of: deviceCard, matching: find.text('Lock screen · Ready')), findsOneWidget);
      expect(find.descendant(of: deviceCard, matching: find.text('Web filter · Limited')), findsOneWidget);
      expect(find.descendant(of: deviceCard, matching: find.text('• Display over other apps')), findsOneWidget);
      expect(
        find.descendant(of: deviceCard, matching: find.text('This phone has not reported what it can do yet.')),
        findsNothing,
      );
    });

    /// The other side of the same branch: a current server always sends the object and puts
    /// `reportedAt: null` inside it for a phone that never reported. Testing the object alone would show
    /// an empty "Phone setup" block to every parent of a phone that has not checked in yet.
    testWidgets('a server-sent setup with no reportedAt still reads as "has not reported" in PermissionsScreen', (tester) async {
      final me = familyMeTwoChildren();
      (me['devices'] as List)[0]['setup'] = {
        'reportedAt': null,
        'stale': true,
        'features': <String, String>{},
        'missing': <String>[],
        'profiles': null,
        'groups': null,
      };
      final api = FakeApiClient(standardRoutes(familyMe: me));
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);
      expect(find.byKey(const ValueKey('phoneSetupSection')), findsNothing);

      await pumpScreen(tester, const PermissionsScreen(), api);
      final deviceId = (me['devices'] as List)[0]['id'] as String;
      final deviceCard = find.byKey(ValueKey('permissionsDeviceCard-$deviceId'));
      expect(deviceCard, findsOneWidget);
      expect(
        find.descendant(of: deviceCard, matching: find.text('This phone has not reported what it can do yet.')),
        findsOneWidget,
      );
      expect(find.descendant(of: deviceCard, matching: find.text('Phone setup')), findsNothing);
    });

    testWidgets('a stale-but-awake device keeps the server word; 0% battery chip is hidden', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-2'), api);

      expect(find.text('Galaxy A14'), findsOneWidget);
      // #601: the server says online, so the page says online; lastSeen is a separate age line.
      expect(find.text('Android 13 · online'), findsOneWidget);
      expect(find.text('0%'), findsNothing);
    });

    testWidgets('Ring/Lock/Unlock POST device commands and confirm via snackbar', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      for (final (label, command) in [('Ring', 'ring'), ('Lock', 'lock'), ('Unlock', 'unlock')]) {
        // #969: the card grew two scope headings and a status line, so the controls sit lower than the 600 px
        // test viewport. Scroll them into view instead of shrinking the card for the test's convenience.
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await flushFakeHttp(tester);
        expect(find.textContaining('$label queued for Pixel 7a'), findsOneWidget);
        // Plan 3.6: the toast must not claim delivery for a pending command.
        expect(find.textContaining(RegExp(r'\bsent\b', caseSensitive: false)), findsNothing);
        expect(api.calls('POST', '/v1/devices/dev-1/command').last.body['command'], command);
        // Run out the 4s snackbar before the next command — ScaffoldMessenger
        // queues snackbars, and pumpAndSettle alone returns while the display
        // timer is still pending.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      }

      final posts = api.calls('POST', '/v1/devices/dev-1/command');
      expect(posts, hasLength(3));
    });

    testWidgets('a refused command reports the reason instead of "queued"', (tester) async {
      // Issue #221: the API refuses a locate_now the phone's last telemetry says it cannot answer.
      // The toast must carry the reason; saying "queued" is the silent failure the refusal removes.
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/dev-1/command': (_) => {
              'published': false,
              'status': 'failed',
              'reason': 'background_location_missing',
            },
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      await tester.ensureVisible(find.text('Lock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lock'));
      await flushFakeHttp(tester);

      expect(find.textContaining('Allow all the time'), findsOneWidget);
      expect(find.textContaining('not sent'), findsOneWidget);
      expect(find.textContaining('queued'), findsNothing);
    });

    testWidgets('a lock refused because the lock screen cannot hold shows the reason', (tester) async {
      // Issue #231 review D1 and #389 review: the agent refuses a lock unless its accessibility service
      // is running, because nothing re-raises the screen after Home. The toast must name that fix and
      // must not offer the overlay alone, which cannot hold — and never "queued".
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/dev-1/command': (_) => {
              'published': false,
              'status': 'failed',
              'reason': 'lock_screen_unavailable',
            },
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      await tester.ensureVisible(find.text('Lock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lock'));
      await flushFakeHttp(tester);

      expect(find.textContaining("accessibility service"), findsOneWidget);
      expect(find.textContaining('Display over other apps'), findsNothing);
      expect(find.textContaining('queued'), findsNothing);
    });

    testWidgets('a command the device settled failed shows why on the card', (tester) async {
      // Issue #231: this refusal arrives as an ack after the POST returned `pending`, so the card is
      // often the only place the parent ever sees the reason.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/devices/dev-1/commands/history': (_) => {
              'items': [
                commandJson('cmd-failed', 'lock', 'failed', DateTime.now().subtract(const Duration(minutes: 3)),
                    deliveredAt: DateTime.now().subtract(const Duration(minutes: 3)),
                    ackedAt: DateTime.now().subtract(const Duration(minutes: 2)),
                    result: const {'reason': 'lock_screen_unavailable'}),
              ],
            },
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      expect(
        find.textContaining("The lock can't hold on your child's device"),
        findsOneWidget,
      );
    });

    testWidgets('an unknown refusal reason shows a localized failure instead of the raw code or "queued" (R-ID-1)', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/dev-1/command': (_) => {
              'published': false,
              'status': 'failed',
              'reason': 'some_new_reason',
            },
      });
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);

      await tester.ensureVisible(find.text('Lock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lock'));
      await flushFakeHttp(tester);

      final en = lookupAppLocalizations(const Locale('en'));
      expect(find.text(en.commandFailed), findsOneWidget);
      expect(find.textContaining('some_new_reason'), findsNothing);
      expect(find.textContaining('queued'), findsNothing);
    });
  });

  group('Internet pause pill (Feature #11)', () {
    /// Returns a completed current request after each successful POST.
    FakeApiClient pausedApi({required bool startPaused}) {
      String? action = startPaused ? 'pause' : null;
      return FakeApiClient({
        ...standardRoutes(),
        'GET /v1/controls/children/child-1/status': (_) => {
              'paused': action == 'pause',
              if (action != null)
                'internetRequest': {
                  'action': action,
                  'devices': [{'deviceId': 'dev-1', 'commandId': 'c1', 'status': 'acked'}],
                },
            },
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'POST /v1/controls/children/child-1/pause': (_) {
          action = 'pause';
          return {'ok': true};
        },
        'POST /v1/controls/children/child-1/resume': (_) {
          action = 'resume';
          return {'ok': true};
        },
      });
    }

    testWidgets('pill shows a completed pause after the current request is acknowledged', (tester) async {
      final api = pausedApi(startPaused: true);
      await pumpScreen(tester, const DashboardScreen(), api);

      final alexCard = find.ancestor(of: find.text('Alex'), matching: find.byType(Card));
      expect(find.descendant(of: alexCard, matching: find.text('Internet paused')), findsOneWidget);
      expect(find.descendant(of: alexCard, matching: find.text('Internet')), findsNothing);
      // Sam's status is false → green pill.
      final samCard = find.ancestor(of: find.text('Sam'), matching: find.byType(Card));
      expect(find.descendant(of: samCard, matching: find.text('Internet')), findsOneWidget);
    });

    testWidgets('tap → confirm dialog → POSTs pause and flips the pill', (tester) async {
      final api = pausedApi(startPaused: false);
      await pumpScreen(tester, const DashboardScreen(), api);
      final alexCard = find.ancestor(of: find.text('Alex'), matching: find.byType(Card));
      expect(find.descendant(of: alexCard, matching: find.text('Internet')), findsOneWidget);

      await tester.tap(find.descendant(of: alexCard, matching: find.text('Internet')));
      await tester.pumpAndSettle();
      expect(find.text('Pause internet for Alex?'), findsOneWidget);
      expect(find.text(lookupAppLocalizations(const Locale('en')).pauseInternetBody), findsOneWidget);

      await tester.tap(find.text('Pause'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/controls/children/child-1/pause'), hasLength(1));
      expect(find.descendant(of: alexCard, matching: find.text('Internet paused')), findsOneWidget);
    });

    // The question is three sentences. Mutant: drop `scrollable` from the dialog.
    testWidgets('pause and cancel stay reachable on a small screen with large text, in every language', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final locale in AppLocalizations.supportedLocales) {
        await tester.pumpWidget(ProviderScope(
          key: ValueKey(locale),
          overrides: [apiClientProvider.overrideWithValue(pausedApi(startPaused: false))],
          child: localizedTestApp(
            Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => toggleInternetWithConfirm(
                    context, ref, const Child(id: 'child-1', familyId: 'fam-1', displayName: 'Alex'), false),
                child: const Text('open'),
              ),
            ),
            locale: locale,
          ),
        ));
        await tester.pumpAndSettle();
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        final dialog = find.byType(AlertDialog);
        expect(find.descendant(of: dialog, matching: find.text(l10n.pause)).hitTestable(), findsOneWidget, reason: '$locale');
        expect(find.descendant(of: dialog, matching: find.text(l10n.cancel)).hitTestable(), findsOneWidget, reason: '$locale');
        expect(drainExceptions(tester), isEmpty, reason: '$locale');
      }
    });

    // The same words stand on the button of the home page, and a button has no full stop.
    testWidgets('the window about sending again speaks in whole sentences, in every language', (tester) async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        final stop = locale.languageCode == 'ur' ? '۔' : '.';
        for (final pause in [true, false]) {
          await tester.pumpWidget(ProviderScope(
            key: ValueKey('$locale $pause'),
            overrides: [apiClientProvider.overrideWithValue(pausedApi(startPaused: pause))],
            child: localizedTestApp(
              Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => toggleInternetWithConfirm(
                      context, ref, const Child(id: 'child-1', familyId: 'fam-1', displayName: 'Alex'), !pause,
                      retry: ChildInternetStatus(action: pause ? 'pause' : 'resume')),
                  child: const Text('open'),
                ),
              ),
              locale: locale,
            ),
          ));
          await tester.pumpAndSettle();
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          final button = pause ? l10n.internetRetryPause : l10n.internetRetryResume;
          expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('$button$stop')), findsOneWidget,
              reason: '$locale, pause: $pause');
          expect(button.endsWith(stop), isFalse, reason: '$locale, pause: $pause');
        }
      }
    });

    testWidgets('cancel on the confirm dialog keeps the pill unchanged and skips the POST', (tester) async {
      final api = pausedApi(startPaused: false);
      await pumpScreen(tester, const DashboardScreen(), api);
      final alexCard = find.ancestor(of: find.text('Alex'), matching: find.byType(Card));

      await tester.tap(find.descendant(of: alexCard, matching: find.text('Internet')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/controls/children/child-1/pause'), isEmpty);
      expect(find.descendant(of: alexCard, matching: find.text('Internet')), findsOneWidget);
    });

    testWidgets('paused pill → confirm resume → POSTs resume and flips back', (tester) async {
      final api = pausedApi(startPaused: true);
      await pumpScreen(tester, const DashboardScreen(), api);
      final alexCard = find.ancestor(of: find.text('Alex'), matching: find.byType(Card));
      expect(find.descendant(of: alexCard, matching: find.text('Internet paused')), findsOneWidget);

      await tester.tap(find.descendant(of: alexCard, matching: find.text('Internet paused')));
      await tester.pumpAndSettle();
      expect(find.text('Resume internet for Alex?'), findsOneWidget);

      await tester.tap(find.text('Resume'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/controls/children/child-1/resume'), hasLength(1));
      expect(find.descendant(of: alexCard, matching: find.text('Internet resumed')), findsOneWidget);
    });

    testWidgets('404 status is treated as not paused', (tester) async {
      // standardRoutes has no controls routes — the fake answers 404.
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);

      expect(api.calls('GET', '/v1/controls/children/child-1/status'), hasLength(1));
      final alexCard = find.ancestor(of: find.text('Alex'), matching: find.byType(Card));
      expect(find.descendant(of: alexCard, matching: find.text('Internet')), findsOneWidget);
      expect(find.text('Internet paused'), findsNothing);
    });

  });

  group('Pairing screen', () {
    // NOTE: no pumpAndSettle while the pairing screen is open — its 1s
    // countdown timer would make pumpAndSettle time out. Short pumps flush the
    // fake POST.
    Future<void> openPairing(WidgetTester tester, FakeApiClient api) async {
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api);
      await tester.tap(find.text('Pair a device'));
      await flushFakeHttp(tester);
    }

    /// Pops the pairing route and lets the countdown timer dispose.
    Future<void> closePairing(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    testWidgets('POSTs /v1/devices/pair on open and shows the QR and the 6-digit code', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await openPairing(tester, api);

      final posts = api.calls('POST', '/v1/devices/pair');
      expect(posts, hasLength(1));
      expect(posts.single.body['childId'], 'child-1');
      expect(find.text('482916'), findsOneWidget);
      expect(find.textContaining('Expires in'), findsOneWidget);
      expect(find.byKey(const ValueKey('pairingQr')), findsOneWidget);

      await closePairing(tester);
    });

    testWidgets('Regenerate button re-POSTs the pair request', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await openPairing(tester, api);

      await tester.tap(find.byKey(const ValueKey('pairingRegenerate')));
      await flushFakeHttp(tester);

      expect(api.calls('POST', '/v1/devices/pair'), hasLength(2));
      expect(find.text('482916'), findsOneWidget);

      await closePairing(tester);
    });
  });

  group('AlertsScreen', () {
    Color severityIconColor(WidgetTester tester, String title) {
      final tile = find.ancestor(of: find.text(title), matching: find.byType(AlertTile));
      return tester.widget<Icon>(find.descendant(of: tile, matching: find.byIcon(Icons.circle))).color!;
    }

    testWidgets('severity icons are colored and the list is grouped by day', (tester) async {
      final alertItems = defaultAlerts();
      final api = FakeApiClient(standardRoutes(alerts: alertItems));
      await pumpScreen(tester, const AlertsScreen(), api);

      expect(severityIconColor(tester, 'SOS pressed'), Colors.red);
      expect(severityIconColor(tester, 'Blocked site'), Colors.amber);
      expect(severityIconColor(tester, 'Daily limit reached'), Colors.blue);

      // Grouped under one header per distinct local day.
      String dayLabel(DateTime at) => DateFormat.yMMMMEEEEd().format(DateTime(at.year, at.month, at.day));
      final days = {
        for (final a in alertItems) dayLabel(DateTime.parse(a['createdAt'] as String).toLocal()),
      };
      for (final day in days) {
        expect(find.text(day), findsOneWidget);
      }
      expect(days.length, greaterThanOrEqualTo(2));
    });

    testWidgets('swiping an alert dismisses it and POSTs the ack', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const AlertsScreen(), api);
      expect(find.text('SOS pressed'), findsOneWidget);

      await tester.drag(find.text('SOS pressed'), const Offset(-600, 0));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/alerts/a3/ack'), hasLength(1));
      expect(find.text('SOS pressed'), findsNothing);
      expect(find.text('Blocked site'), findsOneWidget);
    });

    testWidgets('shows an empty state when there are no alerts', (tester) async {
      final api = FakeApiClient(standardRoutes(alerts: const []));
      await pumpScreen(tester, const AlertsScreen(), api);

      expect(find.text('No alerts yet'), findsOneWidget);
      expect(find.byType(AlertTile), findsNothing);
    });
  });

  group('RulesEditorScreen', () {
    Future<void> pumpRules(WidgetTester tester, FakeApiClient api) =>
        pumpScreen(tester, const RulesEditorScreen(childId: 'child-1'), api);

    testWidgets('screen-time slider changes the daily limit text', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpRules(tester, api);

      await openRule(tester, RulesSection.limits);
      expect(find.text('Daily limit: 2 hours'), findsOneWidget);
      // #1577: a 200 px drag now reaches the 24 h cap, where the label reads "No limit";
      // a small drag keeps this test about the label following the thumb.
      await tester.drag(find.byType(Slider).first, const Offset(40, 0));
      await tester.pumpAndSettle();

      expect(find.text('Daily limit: 2 hours'), findsNothing);
      final label = tester.widgetList<Text>(find.byWidgetPredicate(
        (w) => w is Text && (w.data ?? '').startsWith('Daily limit:'),
      ));
      expect(label, hasLength(1));
      expect(label.single.data, matches(RegExp(r'^Daily limit: \d+ (minutes?|hours?)( and \d+ minutes?)?$')));
    });

    testWidgets('SafeSearch switch toggles the web-filter model', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpRules(tester, api);

      await tester.tap(find.text('Web filter'));
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(SwitchListTile, 'Enforce SafeSearch');
      // The recommended-protection header pushed this tile below the fold.
      await tester.scrollUntilVisible(tile, 150, scrollable: webFilterScrollable());
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    });

    testWidgets('remove an app rule row', (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpRules(tester, api);

      await tester.tap(find.text('Apps'));
      await tester.pumpAndSettle();
      // U33 (#868): the row names the app and shows its icon; the package id is never shown, and the
      // package-id dialog that used to add a rule is gone, so this row can only be removed here.
      expect(find.text('Game'), findsOneWidget);
      expect(find.text('com.example.game'), findsNothing);

      final gameCard = find.ancestor(of: find.text('Game'), matching: find.byType(Card));
      await tester.tap(find.descendant(of: gameCard, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();
      expect(find.text('Game'), findsNothing);
    });

    testWidgets('Save retries removal of the final app rule after a refusal', (tester) async {
      var saveAttempts = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'PATCH /v1/rules/child-1': (request) {
          saveAttempts++;
          if (saveAttempts == 1) {
            return const FakeHttpError(428, {'error': 'parental_consent_required'});
          }
          return request.body;
        },
      });
      await pumpRules(tester, api);

      await tester.tap(find.text('Apps'));
      await tester.pumpAndSettle();
      final gameCard = find.ancestor(of: find.text('Game'), matching: find.byType(Card));
      await tester.tap(find.descendant(of: gameCard, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final firstSave = api.calls('PATCH', '/v1/rules/child-1');
      expect(firstSave, hasLength(1));
      expect(firstSave.single.body, {'appRules': <Object>[]});
      expect(find.byKey(const ValueKey('rules-save-error-banner')), findsOneWidget);
      expect(find.text('Rules saved'), findsNothing);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // Advancing the saved baseline before the request succeeds empties this retry.
      final saves = api.calls('PATCH', '/v1/rules/child-1');
      expect(saves, hasLength(2));
      expect(saves.last.body, {'appRules': <Object>[]});
      expect(find.byKey(const ValueKey('rules-save-error-banner')), findsNothing);
      expect(find.text('Rules saved'), findsOneWidget);
    });
  });

  group('RulesEditorScreen — recommended protection (Feature #1)', () {
    Future<void> pumpWebFilter(WidgetTester tester, FakeApiClient api) async {
      await pumpScreen(tester, const RulesEditorScreen(childId: 'child-1'), api);
      await tester.tap(find.text('Web filter'));
      await tester.pumpAndSettle();
    }

    Finder recommendedSwitch() => find.widgetWithText(SwitchListTile, 'Recommended protection');

    /// Scrolls the lazy web-filter list until [finder]'s widget is built.
    Future<void> reveal(WidgetTester tester, Finder finder) async {
      await tester.scrollUntilVisible(finder, 150, scrollable: webFilterScrollable());
      await tester.pumpAndSettle();
    }

    Finder categoryTile(String category) => find.byKey(ValueKey('category-$category'));

    bool categoryChecked(WidgetTester tester, String category) =>
        tester.widget<CheckboxListTile>(categoryTile(category)).value!;

    testWidgets('switch is ON when all 13 recommended categories are blocked', (tester) async {
      final api = FakeApiClient(standardRoutes(blockedCategories: kRecommendedCategories));
      await pumpWebFilter(tester, api);

      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isTrue);
      for (final c in kRecommendedCategories) {
        await reveal(tester, categoryTile(c));
        expect(categoryChecked(tester, c), isTrue, reason: '$c should be checked');
      }
    });

    testWidgets('turning OFF shows a confirm dialog, then unchecks all 13', (tester) async {
      final api = FakeApiClient(standardRoutes(blockedCategories: kRecommendedCategories));
      await pumpWebFilter(tester, api);
      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isTrue);

      await tester.tap(recommendedSwitch());
      await tester.pumpAndSettle();
      expect(find.text('Disabling recommended categories reduces protection. Continue?'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isFalse);
      for (final c in kRecommendedCategories) {
        await reveal(tester, categoryTile(c));
        expect(categoryChecked(tester, c), isFalse, reason: '$c should be unchecked');
      }

      // The uncheck is part of the draft and is what gets saved.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      expect((patches.single.body['webFilter'] as Map)['blockedCategories'], isEmpty);
    });

    testWidgets('cancel on the confirm dialog keeps all 13 checked', (tester) async {
      final api = FakeApiClient(standardRoutes(blockedCategories: kRecommendedCategories));
      await pumpWebFilter(tester, api);

      await tester.tap(recommendedSwitch());
      await tester.pumpAndSettle();
      expect(find.text('Disabling recommended categories reduces protection. Continue?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isTrue);
      for (final c in kRecommendedCategories) {
        await reveal(tester, categoryTile(c));
        expect(categoryChecked(tester, c), isTrue, reason: '$c should stay checked');
      }
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    });

    testWidgets('partial selection shows the switch OFF; turning ON checks all 13', (tester) async {
      final api = FakeApiClient(standardRoutes()); // default fixture blocks only 'pornography'
      await pumpWebFilter(tester, api);

      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isFalse);
      expect(categoryChecked(tester, 'pornography'), isTrue);

      await tester.tap(recommendedSwitch());
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isTrue);
      for (final c in kRecommendedCategories) {
        await reveal(tester, categoryTile(c));
        expect(categoryChecked(tester, c), isTrue, reason: '$c should be checked');
      }
      // Flip4, 11 Dec: recommended protection never switches on an optional category. Karim, 25 Dec: a normal
      // build doesn't list one, so this also reads what is saved.
      expect(categoryTile('lgbt'), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final saved = api.calls('PATCH', '/v1/rules/child-1').single.body['webFilter'] as Map;
      expect(saved['blockedCategories'], unorderedEquals(kRecommendedCategories));
    });

    // Flip4, 11 Dec (Karim): LGBT is an optional category a parent turns on by itself, and it is saved.
    // Mutant: dropping the optional categories from the list fails the reveal; adding 'lgbt' to the
    // recommended list fails the saved list above. Karim, 25 Dec: only in a build that goes with Full.
    testWidgets('with Full, the optional LGBT category is listed, off by default, and saved when checked',
        (tester) async {
      debugFullChildHelp = true;
      addTearDown(() => debugFullChildHelp = false);
      final api = FakeApiClient(standardRoutes(blockedCategories: kRecommendedCategories));
      await pumpWebFilter(tester, api);

      expect(tester.widget<SwitchListTile>(recommendedSwitch()).value, isTrue);
      await reveal(tester, categoryTile('lgbt'));
      expect(find.text('LGBT'), findsOneWidget);
      expect(categoryChecked(tester, 'lgbt'), isFalse);

      await tester.tap(categoryTile('lgbt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      expect((patches.single.body['webFilter'] as Map)['blockedCategories'], contains('lgbt'));
    });
  });

  group('Layout robustness (320x568)', () {
    testWidgets('dashboard with long names does not overflow', (tester) async {
      final api = FakeApiClient(standardRoutes(
        familyMe: familyMeTwoChildren(
          alexName: 'Alexandra Maximiliana Featherstonehaugh',
          alexModel: 'Google Pixel 7a Prototype Ultra Wide Edition',
        ),
      ));
      await pumpScreen(tester, const DashboardScreen(), api, surface: const Size(320, 568));

      expect(find.text('Alexandra Maximiliana Featherstonehaugh'), findsOneWidget);
      final exceptions = drainExceptions(tester);
      expect(exceptions, isEmpty, reason: exceptions.join('\n'));
    });

    testWidgets('child detail with a long device model does not overflow', (tester) async {
      final api = FakeApiClient(standardRoutes(
        familyMe: familyMeTwoChildren(
          alexName: 'Alexandra Maximiliana Featherstonehaugh',
          alexModel: 'Samsung Galaxy S24 Ultra Enterprise Edition 5G',
        ),
      ));
      await pumpScreen(tester, const ChildDetailScreen(childId: 'child-1'), api, surface: const Size(320, 568));

      expect(find.text('Samsung Galaxy S24 Ultra Enterprise Edition 5G'), findsOneWidget);
      final exceptions = drainExceptions(tester);
      expect(exceptions, isEmpty, reason: exceptions.join('\n'));
    });
  });
}

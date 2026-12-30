import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/remove_child_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  FakeApiClient buildClient({
    Map<String, dynamic>? familyMe,
    FakeRoute? onDeleteChild,
    List<Map<String, dynamic>> alerts = const [],
  }) {
    final me = familyMe ?? familyMeTwoChildren();
    return FakeApiClient({
      'GET /v1/family/me': (_) => me,
      'GET /v1/alerts': (_) => {
            'items': alerts,
            'meta': {'total': alerts.length, 'page': 1, 'limit': 20},
          },
      'GET /v1/devices/dev-1/commands/history': (_) => {'commands': []},
      'GET /v1/devices/dev-2/commands/history': (_) => {'commands': []},
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
      'DELETE /v1/family/children/child-1': onDeleteChild ??
          (_) => {
                'erased': true,
                'childId': 'child-1',
                'deletedDevices': ['dev-1'],
              },
    });
  }

  group('shouldRefreshOn401 (#1129)', () {
    test('returns false on 401 reauth_failed and mfa_reenroll_required from DELETE /v1/family/children/:id', () {
      final opts = RequestOptions(path: '/v1/family/children/child-1', method: 'DELETE');
      final reauthResp = Response<dynamic>(
        requestOptions: opts,
        statusCode: 401,
        data: {'error': 'reauth_failed'},
      );
      final reenrollResp = Response<dynamic>(
        requestOptions: opts,
        statusCode: 401,
        data: {'error': 'mfa_reenroll_required'},
      );
      final expiredResp = Response<dynamic>(
        requestOptions: opts,
        statusCode: 401,
        data: {'error': 'unauthorized'},
      );

      expect(shouldRefreshOn401(opts, reauthResp), isFalse);
      expect(shouldRefreshOn401(opts, reenrollResp), isFalse);
      expect(shouldRefreshOn401(opts, expiredResp), isTrue);
    });
  });

  group('ChildDetailScreen entry point (#1129)', () {
    testWidgets('owner sees Remove child button under a divider at bottom of Overview', (tester) async {
      final api = buildClient();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
        ),
      );
      await tester.pumpAndSettle();

      final buttonFinder = find.byKey(const ValueKey('removeChildEntryButton'));
      await tester.scrollUntilVisible(buttonFinder, 250, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();

      expect(buttonFinder, findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);
      expect(find.textContaining('Alex'), findsWidgets);
    });

    testWidgets('co-parent and guardian do NOT see Remove child button', (tester) async {
      for (final role in ['co-parent', 'guardian']) {
        final me = familyMeTwoChildren();
        (me['parent'] as Map<String, dynamic>)['role'] = role;
        final api = buildClient(familyMe: me);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -1000));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('removeChildEntryButton')),
          findsNothing,
          reason: '$role must not see Remove child entry point',
        );
      }
    });
  });

  group('RemoveChildScreen confirm + re-auth (#1129)', () {
    testWidgets('confirm disabled when empty, shows TOTP only when MFA enabled, handles 401/429/500 inline', (tester) async {
      var statusToReturn = 401;
      var errorCode = 'reauth_failed';
      final me = familyMeTwoChildren();
      (me['parent'] as Map<String, dynamic>)['mfaEnabled'] = true;

      final api = buildClient(
        familyMe: me,
        onDeleteChild: (_) => FakeHttpError(statusToReturn, {'error': errorCode, 'retryAt': '2026-12-29T10:30:00.000Z'}),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(const RemoveChildScreen(childId: 'child-1')),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('removeChildCodeField')), findsOneWidget);
      FilledButton confirmBtn() =>
          tester.widget<FilledButton>(find.byKey(const ValueKey('removeChildConfirmButton')));
      expect(confirmBtn().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('removeChildPasswordField')), 'bad-pass');
      await tester.enterText(find.byKey(const ValueKey('removeChildCodeField')), '123456');
      await tester.pump();
      expect(confirmBtn().onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(
        find.text('That password or code is not right. Nothing was removed.'),
        findsOneWidget,
      );

      statusToReturn = 429;
      errorCode = 'too_many_requests';
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(
        find.text('Too many attempts. Wait a few minutes and try again. Nothing was removed.'),
        findsOneWidget,
      );

      statusToReturn = 409;
      errorCode = 'recent_two_step_reset';
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Two-step verification was reset on your account.'), findsOneWidget);

      statusToReturn = 500;
      errorCode = 'internal_error';
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          "We couldn't confirm whether \u2068Alex\u2069 was removed. Check your family list before trying again.",
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Nothing was removed'), findsNothing);
    });

    // #2521: Remove child shows accountPasswordLabel + accountPasswordNotPin, and hides helper on error.
    testWidgets('#2521 shows account password label and hides helper while a refused-password error stands',
        (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      final api = buildClient(
        onDeleteChild: (_) => const FakeHttpError(401, {'error': 'reauth_failed'}),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(const RemoveChildScreen(childId: 'child-1')),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(en.accountPasswordLabel), findsOneWidget);
      expect(find.text(en.passwordLabel), findsNothing);
      expect(find.text(en.accountPasswordNotPin), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('removeChildPasswordField')), 'bad-pass');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('removeChildError')), findsOneWidget);
      expect(find.text(en.accountPasswordNotPin), findsNothing,
          reason: 'helper line must be hidden while the refused-password error stands');
    });

    testWidgets('shows spinner + readOnly fields while saving, then routes to / with snackbar on 200', (tester) async {
      final completer = Completer<Object?>();
      final api = buildClient(onDeleteChild: (_) => FakeDeferred(completer.future));
      final router = GoRouter(
        initialLocation: '/child/child-1/remove',
        routes: [
          GoRoute(path: '/', builder: (_, __) => const Scaffold(body: Text('HOME_EMPTY_OR_DASHBOARD'))),
          GoRoute(
            path: '/child/:id/remove',
            builder: (_, s) => RemoveChildScreen(childId: s.pathParameters['id']!),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MaterialApp.router(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // MFA is off in default fixture -> code field must be absent.
      expect(find.byKey(const ValueKey('removeChildCodeField')), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('removeChildPasswordField')), 'CorrectPass!');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pump();

      expect(find.byKey(const ValueKey('removeChildSavingSpinner')), findsOneWidget);
      final pwField = tester.widget<TextField>(find.byKey(const ValueKey('removeChildPasswordField')));
      expect(pwField.readOnly, isTrue);

      completer.complete({'erased': true, 'childId': 'child-1', 'deletedDevices': ['dev-1']});
      await tester.pumpAndSettle();

      expect(api.calls('DELETE', '/v1/family/children/child-1'), hasLength(1));
      expect(api.calls('DELETE', '/v1/family/children/child-1').single.body['password'], 'CorrectPass!');
      expect(find.text('HOME_EMPTY_OR_DASHBOARD'), findsOneWidget);
      expect(find.textContaining('was removed. Their phones are no longer protected.'), findsOneWidget);
    });

    testWidgets('320x568 @ 200% EN and AR renders with zero overflow and stacks destructive button last', (tester) async {
      for (final locale in [const Locale('en'), const Locale('ar')]) {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final me = familyMeTwoChildren();
        (me['parent'] as Map<String, dynamic>)['mfaEnabled'] = true;
        final api = buildClient(familyMe: me);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 568),
                textScaler: TextScaler.linear(2.0),
              ),
              child: localizedTestApp(
                const RemoveChildScreen(childId: 'child-1'),
                locale: locale,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'overflow in $locale at 320x568 @ 200%');
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('removeChildConfirmButton')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'overflow after scroll in $locale at 320x568 @ 200%');
        expect(find.byKey(const ValueKey('removeChildStackedButtons')), findsOneWidget);

        final cancelY = tester.getTopLeft(find.byKey(const ValueKey('removeChildCancelButton'))).dy;
        final confirmY = tester.getTopLeft(find.byKey(const ValueKey('removeChildConfirmButton'))).dy;
        expect(confirmY, greaterThan(cancelY), reason: 'destructive button must be last when stacked');
      }
    });

    testWidgets('lost DELETE response (no HTTP response) shows unconfirmed copy and never claims nothing was removed in EN or AR (#1408)', (tester) async {
      // Mutant: restoring "Nothing was removed." / "لم يُحذف أي شيء" to deleteChildFailed
      // breaks both the negative and exact-string assertions below when a committed DELETE loses its reply.
      for (final locale in [const Locale('en'), const Locale('ar')]) {
        var deleteAttempted = false;
        final api = buildClient(
          onDeleteChild: (_) {
            deleteAttempted = true;
            return const FakeNetworkError();
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(
              const RemoveChildScreen(childId: 'child-1'),
              locale: locale,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byKey(const ValueKey('removeChildPasswordField')), 'CorrectPass!');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
        await tester.pumpAndSettle();

        expect(deleteAttempted, isTrue);
        if (locale.languageCode == 'en') {
          expect(find.textContaining('Nothing was removed'), findsNothing);
          expect(
            find.text(
              "We couldn't confirm whether \u2068Alex\u2069 was removed. Check your family list before trying again.",
            ),
            findsOneWidget,
          );
        } else {
          expect(find.textContaining('لم يُحذف أي شيء'), findsNothing);
          expect(
            find.text(
              'تعذّر التأكد من إتمام إزالة \u2068Alex\u2069. تحقّق من قائمة العائلة قبل المحاولة مجددًا.',
            ),
            findsOneWidget,
          );
        }
      }
    });

    testWidgets('Arabic 401 and 429 explicit server rejections keep لم يُحذف أي شيء (#1408)', (tester) async {
      // Mutant: removing "لم يُحذف أي شيء" from deleteChildWrongProof or deleteChildRateLimited fails below.
      var statusToReturn = 401;
      var errorCode = 'reauth_failed';
      final api = buildClient(
        onDeleteChild: (_) => FakeHttpError(statusToReturn, {'error': errorCode}),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            const RemoveChildScreen(childId: 'child-1'),
            locale: const Locale('ar'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('removeChildPasswordField')), 'bad-pass');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(find.textContaining('لم يُحذف أي شيء'), findsOneWidget);

      statusToReturn = 429;
      errorCode = 'too_many_requests';
      await tester.tap(find.byKey(const ValueKey('removeChildConfirmButton')));
      await tester.pumpAndSettle();
      expect(find.textContaining('لم يُحذف أي شيء'), findsOneWidget);
    });
  });

  group('Co-parent family-level child_deleted alert (#1129)', () {
    final childDeletedAlert = Alert.fromJson({
      'id': 'al-del-1',
      'childId': null,
      'familyId': 'fam-1',
      'severity': 'warning',
      'category': 'child_deleted',
      'title': 'Layla was removed',
      'body': 'Nadia removed Layla from your family on OSRA.',
      'createdAt': '2026-12-01T06:00:00.000Z',
      'acknowledged': false,
      'metadata': {
        'bodyKey': 'alertBodyChildDeleted',
        'bodyParams': {'who': 'Nadia', 'child': 'Layla'},
      },
    });

    testWidgets('P-14 alert row shows person_remove icon and localized title/body in EN and AR', (tester) async {
      final api = buildClient(alerts: [
        {
          'id': 'al-del-1',
          'childId': null,
          'familyId': 'fam-1',
          'severity': 'warning',
          'category': 'child_deleted',
          'title': 'Layla was removed',
          'body': 'Nadia removed Layla from your family on OSRA.',
          'createdAt': '2026-12-01T06:00:00.000Z',
          'acknowledged': false,
          'metadata': {
            'bodyKey': 'alertBodyChildDeleted',
            'bodyParams': {'who': 'Nadia', 'child': 'Layla'},
          },
        },
      ]);

      for (final locale in [const Locale('en'), const Locale('ar')]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              p14AlertsEnabledProvider.overrideWithValue(true),
            ],
            child: localizedTestApp(
              const AlertsP14Screen(liveRefreshInterval: Duration.zero),
              locale: locale,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('p14-child-deleted-icon-al-del-1')), findsOneWidget);
        expect(find.byIcon(Icons.person_remove), findsOneWidget);
        if (locale.languageCode == 'en') {
          expect(find.textContaining('was removed'), findsOneWidget);
        } else {
          expect(find.textContaining('تمت إزالة'), findsWidgets);
        }
      }
    });

    testWidgets('AlertDetailScreen shows person_remove, localized body, and NO child actions or child header', (tester) async {
      final api = buildClient();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            AlertDetailScreen(
              alertId: childDeletedAlert.id,
              initialAlert: childDeletedAlert,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('alertDetailChildDeletedIcon')), findsOneWidget);
      expect(find.byKey(const ValueKey('alertDetailChildDevice')), findsNothing);
      expect(find.byKey(const ValueKey('alertDetailOpenSocial')), findsNothing);
      expect(
        find.textContaining('data was deleted and their phones are no longer protected.'),
        findsOneWidget,
      );
    });
  });
}

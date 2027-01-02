import 'package:dio/dio.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/help/help_requests_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/help_requests_provider.dart';
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/notification_tap.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// #2031 "Ask for help" in the Parent app: who wrote is shown, what was written only after the parent opens it.
Map<String, dynamic> row(String id, {String child = 'child-1', String name = 'Sara'}) => {
      'id': id,
      'childId': child,
      'childName': name,
      'createdAt': '2027-01-02T10:00:00.000Z',
      'deleteAfter': '2027-02-01T10:00:00.000Z',
    };

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() => SharedPreferences.setMockInitialValues({}));

  FakeApiClient api(Map<String, FakeRoute> routes) => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (_) => {'items': [], 'meta': {'total': 0}},
        'GET /v1/auth/mfa/reset/pending': (_) => {'requests': []},
        ...routes,
      });

  Future<void> pumpAt(WidgetTester tester, FakeApiClient client, String location, {Locale locale = const Locale('en')}) async {
    tester.view.physicalSize = const Size(400, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: location, routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeP07Screen()),
      GoRoute(path: '/help-requests', builder: (_, __) => const HelpRequestsScreen()),
      GoRoute(path: '/help-requests/:id', builder: (_, s) => HelpRequestScreen(id: s.pathParameters['id']!)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [apiClientProvider.overrideWithValue(client)],
      child: MaterialApp.router(
        routerConfig: router,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await tester.pumpAndSettle();
  }

  group('Home', () {
    testWidgets('a new message is a card without the text; once opened it is only the quiet row', (tester) async {
      final client = api({
        'GET /v1/help-requests': (_) => {'items': [row('a')]},
        'GET /v1/help-requests/a': (_) => {...row('a'), 'message': 'please talk to me'},
      });
      await pumpAt(tester, client, '/');
      expect(find.byKey(const ValueKey('homeHelpRequestsCard')), findsOneWidget);
      expect(find.textContaining('please talk'), findsNothing);
      expect(client.requests.where((r) => r.path == '/v1/help-requests/a'), isEmpty);

      await tester.tap(find.byKey(const ValueKey('homeHelpRequestsOpenButton')));
      await tester.pumpAndSettle();
      expect(find.text('please talk to me'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('homeHelpRequestsCard')), findsNothing);
      expect(find.byKey(const ValueKey('homeHelpRequestsTile')), findsOneWidget);
      final stored = (await SharedPreferences.getInstance()).getStringList(kHelpRequestsOpenedKey);
      expect(stored, ['a'], reason: 'the id only');
    });

    testWidgets('nothing is shown to a guardian, on an older server, or without messages', (tester) async {
      for (final answer in <Object>[
        const FakeHttpError(403, {'error': 'role_not_allowed'}),
        const FakeHttpError(404),
        {'items': []},
      ]) {
        await pumpAt(tester, api({'GET /v1/help-requests': (_) => answer}), '/');
        expect(find.byKey(const ValueKey('homeHelpRequestsCard')), findsNothing);
        expect(find.byKey(const ValueKey('homeHelpRequestsTile')), findsNothing);
      }
    });
  });

  group('Message', () {
    testWidgets('deleting asks first and leaves only when the server deleted it', (tester) async {
      Object answer = const FakeHttpError(500);
      final client = api({
        'GET /v1/help-requests': (_) => {'items': [row('a')]},
        'GET /v1/help-requests/a': (_) => {...row('a'), 'message': 'hello'},
        'DELETE /v1/help-requests/a': (_) => answer,
      });
      int deletes() => client.requests.where((r) => r.method == 'DELETE').length;
      await pumpAt(tester, client, '/help-requests');
      await tester.tap(find.byKey(const ValueKey('helpRequest-a')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('helpRequestDelete')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.cancel));
      await tester.pumpAndSettle();
      expect(deletes(), 0);

      Future<void> delete() async {
        await tester.tap(find.byKey(const ValueKey('helpRequestDelete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('helpRequestDeleteConfirm')));
        await tester.pumpAndSettle();
      }

      await delete();
      expect(find.text(en.helpRequestDeleteFailed), findsOneWidget);
      expect(find.text('hello'), findsOneWidget);

      answer = {'deleted': true};
      await delete();
      expect(deletes(), 2);
      expect(find.byType(HelpRequestScreen), findsNothing);
    });

    testWidgets('a screen reader hears which message is new, and two new messages have their own words', (tester) async {
      SharedPreferences.setMockInitialValues({kHelpRequestsOpenedKey: ['b']});
      final two = {'items': [row('a'), row('b', name: 'Omar')]};
      final handle = tester.ensureSemantics();
      await pumpAt(tester, api({'GET /v1/help-requests': (_) => two}), '/help-requests');
      final title = '${en.helpRequestNew}. ';
      expect(find.bySemanticsLabel(RegExp('^${RegExp.escape(title)}.*Sara')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^${RegExp.escape(title)}.*Omar')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Omar')), findsOneWidget);
      handle.dispose();

      SharedPreferences.setMockInitialValues({});
      await pumpAt(tester, api({'GET /v1/help-requests': (_) => two}), '/');
      expect(find.text(en.helpRequestsRead), findsOneWidget);
      expect(find.text(en.helpRequestRead), findsNothing);
      await pumpAt(tester, api({'GET /v1/help-requests': (_) => const FakeHttpError(500)}), '/help-requests');
      expect(find.text(en.helpRequestsLoadFailed), findsOneWidget);
    });

    testWidgets('a message that was taken back says so', (tester) async {
      await pumpAt(tester, api({'GET /v1/help-requests/a': (_) => const FakeHttpError(404)}), '/help-requests/a');
      expect(find.text(en.helpRequestGone), findsOneWidget);
      expect(find.byKey(const ValueKey('helpRequestDelete')), findsNothing);
    });

    testWidgets('the words of the child decide their own direction', (tester) async {
      for (final (text, direction) in [('ساعدني 5', TextDirection.rtl), ('5 help', TextDirection.ltr)]) {
        await pumpAt(tester, api({'GET /v1/help-requests/a': (_) => {...row('a'), 'message': text}}),
            '/help-requests/a', locale: const Locale('ar'));
        expect(tester.widget<Text>(find.byKey(const ValueKey('helpRequestMessage'))).textDirection, direction, reason: text);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('Notification', () {
    Dio dioAnswering(Object? Function() answer) => Dio(BaseOptions(baseUrl: 'http://testserver'))
      ..interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        final body = answer();
        if (body == null) {
          handler.reject(DioException(requestOptions: options, type: DioExceptionType.connectionTimeout));
        } else {
          handler.resolve(Response(requestOptions: options, statusCode: 200, data: body));
        }
      }));

    test('a wake shows each message once, and says neither the name nor the text', () async {
      final deliveries = await fetchHelpRequestDeliveries(dioAnswering(() => {
            'items': [
              {...row('a'), 'message': 'secret'},
            ],
          }), 'jwt') ?? const [];
      expect(planNotifications(alerts: deliveries, alreadyShown: const {}).toShow, hasLength(1));
      expect(planNotifications(alerts: deliveries, alreadyShown: const {'help-a'}).toShow, isEmpty);
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        final shown = VisibleAlert.from(deliveries.single, l10n: l10n, isEnglish: locale.languageCode == 'en');
        expect(shown.title, l10n.helpRequestPushTitle);
        expect('${shown.title} ${shown.body}', isNot(anyOf(contains('Sara'), contains('secret'))));
      }
    });

    test('a list that can not be read is not an empty list', () async {
      expect(await fetchHelpRequestDeliveries(dioAnswering(() => null), 'jwt'), isNull);
      expect(await fetchHelpRequestDeliveries(dioAnswering(() => '<html>'), 'jwt'), isNull);
    });

    test('a tap opens the message, and an alert still opens the alert', () {
      final controller = NotificationTapController();
      controller.recordTap('help-a');
      expect(controller.pendingDestination, '/help-requests/a');
      expect(controller.consumePendingDestination(), '/help-requests/a');
      controller.recordTap('alert-1');
      expect(controller.consumePendingDestination(), '/alerts/alert-1');
    });
  });
}

// "Ask for help" (#2031): every state in English and Arabic, light, dark and 200 % text. Each run checks that nothing
// overflows. To write the pictures for the UI/UX and Arabic Bureaus:
//   OSRA_FRAME_DIR=build/frames-help flutter test test/help_frames_2031_test.dart
// Every name and message is made up.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/help/help_requests_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/help_requests_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

typedef _State = ({String name, String at, List<String> opened, Object list, Object message, List<String> taps});

void main() {
  setUpAll(loadFrameFonts);

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final ar = locale.languageCode == 'ar';
    Map<String, dynamic> row(String id, String at) => {
          'id': id,
          'childId': 'child-1',
          'childName': ar ? 'سارة' : 'Sara',
          'createdAt': at,
          'deleteAfter': '2027-01-31T13:20:00.000Z',
        };
    final one = {'items': [row('a', '2027-01-01T15:20:00.000Z')]};
    final two = {'items': [row('a', '2027-01-01T15:20:00.000Z'), row('b', '2026-12-28T17:05:00.000Z')]};
    final message = {
      ...row('a', '2027-01-01T15:20:00.000Z'),
      'message': ar
          ? 'هل يمكن أن نتحدث الليلة؟ حدث شيء في المدرسة اليوم ولا أعرف ماذا أفعل.'
          : 'Can we talk tonight? Something happened at school today and I don’t know what to do.',
    };
    const failed = FakeHttpError(500);
    final states = <_State>[
      (name: '01-home-one-new', at: '/', opened: [], list: one, message: message, taps: []),
      (name: '02-home-two-new', at: '/', opened: [], list: two, message: message, taps: []),
      (name: '03-home-all-opened', at: '/', opened: ['a', 'b'], list: two, message: message, taps: []),
      (name: '04-list', at: '/help-requests', opened: ['b'], list: two, message: message, taps: []),
      (name: '05-list-empty', at: '/help-requests', opened: [], list: {'items': []}, message: message, taps: []),
      (name: '06-list-failed', at: '/help-requests', opened: [], list: failed, message: message, taps: []),
      (name: '07-message', at: '/help-requests/a', opened: [], list: one, message: message, taps: []),
      (name: '08-message-gone', at: '/help-requests/a', opened: [], list: one, message: const FakeHttpError(404), taps: []),
      (name: '09-message-failed', at: '/help-requests/a', opened: [], list: one, message: failed, taps: []),
      (name: '10-delete-question', at: '/help-requests/a', opened: [], list: one, message: message, taps: ['helpRequestDelete']),
      (
        name: '11-delete-failed', at: '/help-requests/a', opened: [], list: one, message: message,
        taps: ['helpRequestDelete', 'helpRequestDeleteConfirm'],
      ),
    ];

    for (final (dark, scale) in const [(false, 1.0), (true, 1.0), (false, 2.0)]) {
      for (final state in states) {
        final look = scale > 1 ? 'large' : (dark ? 'dark' : 'light');
        final name = '${locale.languageCode}-$look-${state.name}';
        testWidgets(name, (tester) async {
          SharedPreferences.setMockInitialValues({kHelpRequestsOpenedKey: state.opened});
          tester.view.devicePixelRatio = 2;
          tester.view.physicalSize = const Size(390 * 2, 844 * 2);
          addTearDown(tester.view.reset);
          final client = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/alerts': (_) => {'items': [], 'meta': {'total': 0}},
            'GET /v1/auth/mfa/reset/pending': (_) => {'requests': []},
            'GET /v1/help-requests': (_) => state.list,
            'GET /v1/help-requests/a': (_) => state.message,
            'DELETE /v1/help-requests/a': (_) => failed,
          });
          final router = GoRouter(initialLocation: state.at, routes: [
            GoRoute(path: '/', builder: (_, __) => const HomeP07Screen(), routes: [
              GoRoute(path: 'help-requests', builder: (_, __) => const HelpRequestsScreen(), routes: [
                GoRoute(path: ':id', builder: (_, s) => HelpRequestScreen(id: s.pathParameters['id']!)),
              ]),
            ]),
          ]);
          addTearDown(router.dispose);
          final root = GlobalKey();
          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(client)],
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              routerConfig: router,
              theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: RepaintBoundary(key: root, child: child!),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          if (state.name.startsWith('03')) {
            // The quiet row sits below the children.
            await tester.scrollUntilVisible(find.byKey(const ValueKey('homeHelpRequestsTile')), 300,
                scrollable: find.byType(Scrollable).last);
            await tester.pumpAndSettle();
          }
          for (final key in state.taps) {
            final target = find.byKey(ValueKey(key));
            await tester.ensureVisible(target);
            await tester.pumpAndSettle();
            await tester.tap(target);
            await tester.pumpAndSettle();
          }
          final directory = Platform.environment['OSRA_FRAME_DIR'];
          if (directory != null) {
            await tester.runAsync(() async {
            final boundary = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 2);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('$directory/$name.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
            });
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
